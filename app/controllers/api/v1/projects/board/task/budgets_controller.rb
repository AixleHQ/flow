# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        module Task
          class BudgetsController < Task::ApplicationController
            # The editor does not read an answer: it reloads its props after the write.
            def update
              permitted = params.expect(task_budget: [ :workflow_id, *TaskBudgets::Limits::TASK_FIELDS ])
              TaskBudgets::Overrides.apply!(
                task: current_task, workflow_id: permitted[:workflow_id], limits: permitted.to_h.symbolize_keys.except(:workflow_id)
              )
              head :no_content
            rescue TaskBudgets::Invalid => e
              render_refusal(:unprocessable_entity, "invalid_budget", e.message, legacy_as: :errors)
            end
          end
        end
      end
    end
  end
end
