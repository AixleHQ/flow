# frozen_string_literal: true

module Attention
  # What needs a person across every workspace they are in
  # (docs/design/agency-partners.md §6.5): runs that failed, steps waiting for an
  # answer, runs stopped by a provider quota, agent logins that stopped working,
  # a trial running out and a workspace stopped for billing. A query over the
  # person's own memberships and the projects they can open, so it shows only
  # what they could see inside each workspace.
  class Feed
    WINDOW = 7.days
    LIMIT = 200
    TRIAL_WARNING_DAYS = 3

    Item = Struct.new(:kind, :company, :title, :detail, :at, :path, keyword_init: true) do
      def to_h
        { kind: kind, company_id: company.id, company_name: company.name, company_slug: company.slug,
          title: title, detail: detail, at: at&.utc&.iso8601, path: path }
      end
    end

    include Rails.application.routes.url_helpers

    def initialize(user, company_ids: nil, now: Time.current)
      @user = user
      @now = now
      memberships = user.company_memberships.active.includes(:company)
      memberships = memberships.where(company_id: company_ids) if company_ids
      @memberships = memberships.to_a
      @companies = @memberships.map(&:company).index_by(&:id)
    end

    def items
      return [] if @companies.empty?

      (failed_runs + waiting_steps + quota_stops + broken_logins + billing)
        .sort_by { |item| -(item.at || @now).to_f }.first(LIMIT)
    end

    def to_a = items.map(&:to_h)

    def counts
      items.group_by(&:kind).transform_values(&:size)
    end

    private

    def projects
      @projects ||= Project.for_user(@user).where(company_id: @companies.keys).with_state(:active)
    end

    def failed_runs
      WorkflowRun.where(project_id: projects.select(:id), state: "failed", updated_at: (@now - WINDOW)..)
                 .includes(:project, :workflow).order(updated_at: :desc).limit(LIMIT).map do |run|
        Item.new(kind: "failed_run", company: @companies[run.project.company_id],
                 title: "#{run.workflow&.name || 'A workflow'} failed", detail: run.project.name, at: run.updated_at,
                 path: company_project_workflow_run_path(run.project_id, run.id, company_slug: slug(run.project)))
      end
    end

    def waiting_steps
      StepRun.joins(:workflow_run).where(workflow_runs: { project_id: projects.select(:id) }, state: "waiting_input")
             .includes(:step, workflow_run: :project).order(updated_at: :desc).limit(LIMIT).map do |step_run|
        run = step_run.workflow_run
        Item.new(kind: "waiting_step", company: @companies[run.project.company_id],
                 title: "#{step_run.step&.name || 'A step'} waits for an answer", detail: run.project.name,
                 at: step_run.updated_at,
                 path: company_project_workflow_run_path(run.project_id, run.id, company_slug: slug(run.project)))
      end
    end

    def quota_stops
      StepRun.joins(:workflow_run).where(workflow_runs: { project_id: projects.select(:id) })
             .where(error_category: "quota_exceeded", updated_at: (@now - WINDOW)..)
             .includes(:step, workflow_run: :project).order(updated_at: :desc).limit(LIMIT).map do |step_run|
        run = step_run.workflow_run
        Item.new(kind: "quota_stop", company: @companies[run.project.company_id],
                 title: "#{step_run.step&.name || 'A step'} stopped on a provider quota", detail: run.project.name,
                 at: step_run.updated_at,
                 path: company_project_workflow_run_path(run.project_id, run.id, company_slug: slug(run.project)))
      end
    end

    # The person's own logins, as each workspace would use them: an agency
    # credential shows once, in the first client that uses it.
    def broken_logins
      seen = Set.new
      @memberships.flat_map do |membership|
        AgentCredential.usable_by(membership).where(status: "error").includes(:agency).filter_map do |credential|
          next unless seen.add?(credential.id)

          Item.new(kind: "agent_login", company: membership.company,
                   title: "#{credential.agent_type.titleize} needs a new sign-in", detail: credential.refresh_error,
                   at: credential.updated_at, path: login_path_for(credential))
        end
      end
    end

    def billing
      # An agency's people never reach a client's billing (docs/design/agency-partners.md §6.4).
      @memberships.select { |membership| membership.admin? && !membership.delegated? }.filter_map do |membership|
        company = membership.company
        case company.billing_status
        when "payment_failed"
          Item.new(kind: "billing_blocked", company: company, title: "#{company.name} is stopped: a payment failed",
                   at: @now, path: company_settings_billing_path(company_slug: company.slug))
        when "allowance"
          Item.new(kind: "trial_over", company: company, title: "#{company.name}'s trial is over",
                   at: @now, path: company_settings_billing_path(company_slug: company.slug))
        when "trialing"
          days = Billing::Trial.days_left(company)
          next if days > TRIAL_WARNING_DAYS

          Item.new(kind: "trial_ending", company: company,
                   title: "#{company.name}'s trial ends in #{days} #{'day'.pluralize(days)}",
                   at: @now, path: company_settings_billing_path(company_slug: company.slug))
        end
      end
    end

    def slug(project) = @companies[project.company_id].slug

    def login_path_for(credential)
      credential.agency ? connect_agency_agents_path(agency_slug: credential.agency.slug) : profile_path
    end
  end
end
