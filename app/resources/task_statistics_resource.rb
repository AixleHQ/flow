# frozen_string_literal: true

class TaskStatisticsResource < ApplicationResource
  typelize "{ totalCostCents: number }"
  attribute :cost_totals do |result|
    { totalCostCents: result.cost_totals[:total_cost_cents] }
  end

  typelize "{ totalTokens: number }"
  attribute :token_totals do |result|
    { totalTokens: result.token_totals[:total_tokens] }
  end

  typelize "{ totalDurationSeconds: number }"
  attribute :time_totals do |result|
    { totalDurationSeconds: result.time_totals[:total_duration_seconds] }
  end

  # `stale` is the third terminal state a CI gate can end in (reconciliation gave up
  # without a provider verdict) — the Analytics Waits panel counts it, so the
  # generated type has to be able to express it.
  typelize "Array<{ id: number; gateType: \"github_checks_completed\" | \"github_workflow_completed\" | \"gitlab_pipeline_completed\" | \"azure_devops_build_completed\" | \"azure_devops_pr_policies_satisfied\" | \"bitbucket_pr_statuses_completed\"; status: \"pending\" | \"resolved\" | \"stale\"; createdAt: string; resolvedAt: string | null; durationSeconds: number | null }>"
  attribute :gate_stats do |result|
    result.gate_stats.map do |w|
      {
        id: w.id,
        gateType: w.gate_type,
        status: w.status,
        createdAt: w.created_at,
        resolvedAt: w.resolved_at,
        durationSeconds: w.duration_seconds
      }
    end
  end

  typelize "Array<{ workflowId: number; workflowName: string; costCents: number; totalTokens: number; durationSeconds: number }>"
  attribute :workflow_breakdowns do |result|
    result.workflow_breakdowns.map do |b|
      {
        workflowId: b.workflow_id,
        workflowName: b.workflow_name,
        costCents: b.cost_cents,
        totalTokens: b.total_tokens,
        durationSeconds: b.duration_seconds
      }
    end
  end

  def self.tool_row(row)
    { toolName: row.tool_name, calls: row.calls, failures: row.failures, durationMs: row.duration_ms }
  end

  typelize "{ totals: Array<{ toolName: string; calls: number; failures: number; durationMs: number }>; workflows: Array<{ workflowId: number; workflowName: string; tools: Array<{ toolName: string; calls: number; failures: number; durationMs: number }>; steps: Array<{ stepId: number; stepName: string; tools: Array<{ toolName: string; calls: number; failures: number; durationMs: number }> }> }> }"
  attribute :tool_usage do |result|
    usage = result.tool_usage
    {
      totals: usage.totals.map { |t| TaskStatisticsResource.tool_row(t) },
      workflows: usage.workflows.map do |w|
        {
          workflowId: w.workflow_id,
          workflowName: w.workflow_name,
          tools: w.tools.map { |t| TaskStatisticsResource.tool_row(t) },
          steps: w.steps.map do |s|
            { stepId: s.step_id, stepName: s.step_name, tools: s.tools.map { |t| TaskStatisticsResource.tool_row(t) } }
          end
        }
      end
    }
  end
end
