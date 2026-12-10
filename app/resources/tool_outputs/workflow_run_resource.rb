# frozen_string_literal: true

module ToolOutputs
  # get_workflow_run: one run with its step runs in step order and the files it produced.
  class WorkflowRunResource < BaseResource
    typelize_from WorkflowRun

    attributes :id, :workflow_id

    typelize :boolean
    attribute(:draft_test) { |run| run.workflow&.draft? || false }

    typelize "number | null"
    attribute(:draft_of_workflow_id) { |run| run.workflow&.draft_of_id }

    typelize "number | null"
    attribute(:task_number) { |run| run.board_task&.number }

    typelize "string | null"
    attribute(:task_title) { |run| run.board_task&.title }

    attributes :state, :source, :retried_from_run_id, :started_at, :completed_at

    many :step_runs, proc { |step_runs| step_runs.sort_by { |sr| sr.step&.position.to_i } },
         resource: WorkflowRunStepResource

    many :workflow_run_assets, proc { |assets| assets.sort_by(&:name) },
         key: :outputs, resource: RunOutputResource
  end
end
