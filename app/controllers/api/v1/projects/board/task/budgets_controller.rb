# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        module Task
          class BudgetsController < Task::ApplicationController
            def update
              row = TaskBudgets::Overrides.apply!(
                task: current_task, workflow_id: params[:workflow_id].presence, fields: row_fields
              )
              render json: TaskBudgetResource.new(row).to_h
            rescue TaskBudgets::Invalid => e
              render json: { errors: [ e.message ] }, status: :unprocessable_entity
            end

            private

            # The row's own fields as sent, so a value of the wrong shape is refused, not dropped.
            def row_fields
              params.to_unsafe_h.slice(*TaskBudgets::Limits::TASK_FIELDS.map(&:to_s))
            end
          end
        end
      end
    end
  end
end
