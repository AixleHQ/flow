# frozen_string_literal: true

module TaskBudgets
  # Recomputes a task's stored budget spend after one of its runs ended or a
  # session's final usage arrived.
  class RecordSpendJob < ApplicationJob
    queue_as :default

    def perform(board_task_id, workflow_id)
      task = BoardTask.find_by(id: board_task_id)
      return unless task

      SpendRecorder.record!(task, workflow_id: workflow_id)
    end
  end
end
