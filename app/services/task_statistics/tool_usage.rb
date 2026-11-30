# frozen_string_literal: true

module TaskStatistics
  # The platform tools the agents used on a board task: calls, failures and total duration
  # per tool, for the whole task and for each workflow and step of its runs
  # (docs/design/session-tool-usage-analytics.md). One grouped read of session_tool_stats;
  # the totals are summed from those rows.
  class ToolUsage
    ToolRow = Struct.new(:tool_name, :calls, :failures, :duration_ms, keyword_init: true)
    StepUsage = Struct.new(:step_id, :step_name, :tools, keyword_init: true)
    WorkflowUsage = Struct.new(:workflow_id, :workflow_name, :tools, :steps, keyword_init: true)
    Result = Struct.new(:totals, :workflows, keyword_init: true)

    def initialize(task:)
      @task = task
    end

    def call
      rows = grouped_rows
      Result.new(totals: merge(rows), workflows: build_workflows(rows))
    end

    private

    def grouped_rows
      SessionToolStat
        .for_board_task(@task)
        .joins("INNER JOIN steps ON steps.id = step_runs.step_id")
        .joins("INNER JOIN workflows ON workflows.id = workflow_runs.workflow_id")
        .group("workflows.id", "workflows.name", "steps.id", "steps.name", "steps.position",
               "session_tool_stats.tool_name")
        .order("workflows.id", "steps.position", "steps.id", Arel.sql("SUM(session_tool_stats.calls) DESC"),
               "session_tool_stats.tool_name")
        .pluck(
          "workflows.id", "workflows.name", "steps.id", "steps.name", "session_tool_stats.tool_name",
          Arel.sql("SUM(session_tool_stats.calls)"),
          Arel.sql("SUM(session_tool_stats.failures)"),
          Arel.sql("SUM(session_tool_stats.duration_ms)")
        )
        .map do |workflow_id, workflow_name, step_id, step_name, tool_name, calls, failures, duration_ms|
          { workflow_id:, workflow_name:, step_id:, step_name:,
            row: ToolRow.new(tool_name:, calls: calls.to_i, failures: failures.to_i, duration_ms: duration_ms.to_i) }
        end
    end

    def build_workflows(rows)
      rows.group_by { |r| [ r[:workflow_id], r[:workflow_name] ] }.map do |(workflow_id, workflow_name), workflow_rows|
        steps = workflow_rows.group_by { |r| [ r[:step_id], r[:step_name] ] }.map do |(step_id, step_name), step_rows|
          StepUsage.new(step_id:, step_name:, tools: sort(step_rows.map { |r| r[:row] }))
        end
        WorkflowUsage.new(workflow_id:, workflow_name:, tools: merge(workflow_rows), steps:)
      end
    end

    # Adds up the rows of one tool.
    def merge(rows)
      sums = rows.map { |r| r[:row] }.group_by(&:tool_name).map do |tool_name, tool_rows|
        ToolRow.new(tool_name:, calls: tool_rows.sum(&:calls), failures: tool_rows.sum(&:failures),
                    duration_ms: tool_rows.sum(&:duration_ms))
      end
      sort(sums)
    end

    def sort(tool_rows)
      tool_rows.sort_by { |r| [ -r.calls, r.tool_name ] }
    end
  end
end
