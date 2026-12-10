# frozen_string_literal: true

module ToolOutputs
  # One row of list_workflow_runs. The step sessions must be preloaded (SessionsRunsFeed does):
  # tokens, cost and the runtime are summed over them.
  class WorkflowRunRowResource < BaseResource
    typelize_from WorkflowRun

    attributes :id, :workflow_id

    typelize "string | null"
    attribute(:workflow_name) { |run| run.workflow&.name }

    typelize :boolean
    attribute(:draft_test) { |run| run.workflow&.draft? || false }

    typelize "number | null"
    attribute(:draft_of_workflow_id) { |run| run.workflow&.draft_of_id }

    typelize "number | null"
    attribute(:task_number) { |run| run.board_task&.number }

    typelize "string | null"
    attribute(:task_title) { |run| run.board_task&.title }

    typelize :string
    attribute(:state, &:displayed_state)

    attributes :source, :mode, :user_id

    typelize "string | null"
    attribute(:user) { |run| run.user&.email }

    typelize "string | null"
    attribute(:team) { |run| run.picked_from_team&.name }

    typelize "string | null"
    attribute(:agent_type) { |run| sessions(run).first&.agent_type }

    typelize :number
    attribute(:steps_completed) { |run| step_runs(run).count(&:completed?) }

    typelize :number
    attribute(:steps_total, &:step_runs_count)

    typelize :number
    attribute(:total_tokens) { |run| sessions(run).sum(&:total_tokens) }

    typelize :number
    attribute(:cost_cents) { |run| sessions(run).sum(&:cost_cents) }

    attributes :started_at, :execution_started_at, :completed_at, :created_at

    private

    def step_runs(run) = RunListEntryResource.ordered_step_runs(run)
    def sessions(run) = step_runs(run).filter_map(&:terminal_session)
  end
end
