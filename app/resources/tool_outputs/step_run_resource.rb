# frozen_string_literal: true

module ToolOutputs
  # get_step_run: one step run, why it failed, and its container session.
  class StepRunResource < BaseResource
    # Diagnostics, not a log stream: a step's error text can carry a whole
    # container tail, and error_history grows one entry per retry.
    TEXT_LIMIT = 4_000
    HISTORY_LIMIT = 10

    typelize_from StepRun

    attributes :id, :workflow_run_id, :step_id

    typelize "string | null"
    attribute(:step) { |step_run| step_run.step&.name }

    typelize "number | null"
    attribute(:step_position) { |step_run| step_run.step&.position }

    attributes :state, :started_at, :completed_at, :retry_count, :error_category

    typelize "string | null"
    attribute(:error_message) { |step_run| self.class.truncate(step_run.error_message) }

    typelize "Record<string, unknown>[]"
    attribute(:error_history) { |step_run| Array(step_run.error_history).last(HISTORY_LIMIT) }

    typelize :number
    attribute(:error_history_omitted) { |step_run| [ Array(step_run.error_history).size - HISTORY_LIMIT, 0 ].max }

    attributes :skip_reason

    typelize "string | null"
    attribute(:step_note) { |step_run| self.class.truncate(step_run.step_note) }

    one :terminal_session, resource: StepRunSessionResource

    def self.truncate(text)
      return text if text.blank? || text.length <= TEXT_LIMIT

      "#{text[0, TEXT_LIMIT]}... [truncated, #{text.length} chars total]"
    end
  end
end
