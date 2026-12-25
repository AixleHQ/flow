# frozen_string_literal: true

module InternalTools
  module Concerns
    # Why a card put into a column with an auto workflow started no run, for the tool's result.
    module ColumnWorkflowStatus
      private

      # `after_event_id` leaves out the triggers of the card's earlier columns.
      # @return [String, nil] nil when the run started, or the column starts nothing by itself
      def column_workflow_status(task, column, draft_test, after_event_id: 0)
        return unless column.column_workflow_binding&.trigger_mode&.to_sym == :auto
        return "not started: this is a test run of a workflow draft" if draft_test

        event = column_trigger_events(task).where(id: (after_event_id + 1)..).order(:id).last
        return "not started: #{no_trigger_reason(task)}" if event.nil?
        return "not started: no one to run it: #{no_run_owner_reason(task)}" if event.actor.nil?

        dispatch = event.trigger_dispatches.order(:id).last
        return if dispatch&.workflow_run_id
        # A launch that raised goes back to the outbox, and OutboxRelay starts the run later.
        return "has not started a run yet: it will be retried in the background" if event.relay_state != "dispatched"

        "not started: #{dispatch&.detail.to_h["reason"].presence || "the column's workflow did not start a run"}"
      end

      def last_column_trigger_id(task)
        column_trigger_events(task).maximum(:id).to_i
      end

      def column_trigger_events(task)
        TriggerEvent.where(board_task: task, event_type: TriggerEngine::COLUMN_EVENT_TYPE)
      end

      def no_trigger_reason(task)
        return "the task is waiting on a pending gate" if task.gates.pending.exists?

        "the column's workflow ran for this task too recently (its cooldown)"
      end

      def no_run_owner_reason(task)
        return "the session has no user and the task's assignee cannot run workflows" if task.assignee.present?

        "the session has no user and the task has no assignee who can run workflows"
      end
    end
  end
end
