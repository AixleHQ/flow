# frozen_string_literal: true

class Web::Company::AnalyticsController < Web::Company::ApplicationController
  include AnalyticsPeriodParams

  def index
    scope = params.fetch(:scope, "company")
    filter_opts = { company: current_company, user: current_user, scope: scope, period: analytics_window }

    render inertia: "Company/Analytics/AnalyticsPage", props: {
      scope: scope,
      **analytics_period_props,
      summary: InertiaRails.defer(group: "analytics") {
        result = CompanyAnalyticsService.new(**filter_opts).call
        {
          totalSessions: result.total_sessions,
          totalCostCents: result.total_cost_cents,
          totalTokens: result.total_tokens,
          avgCostCentsPerSession: result.avg_cost_cents_per_session,
          workflowsRun: result.workflows_run,
          projectBreakdowns: result.project_breakdowns.map { |p|
            {
              projectId: p.project_id,
              projectName: p.project_name,
              sessions: p.sessions,
              costCents: p.cost_cents,
              tokens: p.tokens
            }
          }
        }
      },
      agent_activity: InertiaRails.defer(group: "analytics") {
        result = CompanyAgentActivityService.new(**filter_opts).call
        {
          agentTypes: result.agent_types,
          sessionsByAgent: result.sessions_by_agent.map { |a|
            { agentType: a.agent_type, sessions: a.sessions, costCents: a.cost_cents, tokens: a.tokens }
          },
          activityOverTime: result.activity_over_time.map { |p|
            { date: p.date, agentType: p.agent_type, sessions: p.sessions }
          }
        }
      },
      sources: InertiaRails.defer(group: "analytics") {
        result = CompanySessionSourceBreakdownService.new(**filter_opts).call
        { sources: result.sources.map { |s| { sessionType: s.session_type, label: s.label, count: s.count } } }
      },
      cost_token: InertiaRails.defer(group: "analytics") {
        result = CompanySessionCostTokenUsageService.new(**filter_opts).call
        {
          timeSeries: result.time_series.map { |p| { date: p.date, costCents: p.cost_cents, totalTokens: p.total_tokens } },
          totals: {
            totalCostCents: result.totals.total_cost_cents,
            totalTokens: result.totals.total_tokens,
            avgCostCentsPerSession: result.totals.avg_cost_cents_per_session
          }
        }
      },
      workflow_costs: InertiaRails.defer(group: "analytics") {
        result = CompanyWorkflowCostAnalyticsService.new(**filter_opts).call
        { timeSeries: result.time_series.map { |p| { date: p.date, costCents: p.cost_cents, totalTokens: p.total_tokens } } }
      },
      worker_waits: InertiaRails.defer(group: "workers") { worker_waits(scope) }
    }
  end

  private

  # What waited for the company's workers, as Company → Workers shows it for right
  # now: where we host only, and never a share of all sessions or of the workers'
  # time (docs/design/worker-priorities.md §7.6). It is the company's queue, so
  # "My activity" has none.
  def worker_waits(scope)
    return nil if scope == "user" || !Deployment.saas?

    waits = Usage::WorkerWaits.call(company: current_company, range: analytics_window.range)
    return nil if waits.nil?

    names = Project.names_for(Project.where(id: waits.projects.map(&:id)).to_a, current_user)
    {
      sessions: waits.sessions,
      seconds: waits.seconds,
      medianSeconds: waits.median,
      p95Seconds: waits.p95,
      bucket: analytics_window.bucket,
      projects: waits.projects.map { |p|
        { projectId: p.id, projectName: names.fetch(p.id, "Project ##{p.id}"), sessions: p.sessions, seconds: p.seconds, p95Seconds: p.p95 }
      },
      hours: waits.hours.map { |h| { at: h.at.iso8601, sessions: h.sessions, seconds: h.seconds } },
      addWorkers: add_workers_prompt.for_past_waits(waits.longest_at_current_workers)
    }
  end
end
