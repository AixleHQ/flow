# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        module Task
          class BudgetsController < Task::ApplicationController
            def show
              render json: payload
            end

            def update
              TaskBudgets::Overrides.apply!(
                task: current_task, workflow_id: budget_params[:workflow_id].presence, measure: budget_params[:measure],
                mode: budget_params[:mode], limit_value: budget_params[:limit_value]
              )
              render json: payload
            rescue TaskBudgets::Invalid => e
              render json: { errors: [ e.message ] }, status: :unprocessable_entity
            end

            private

            def payload
              { entries: TaskBudgets::Status.for(current_task).map { |entry| TaskBudgetEntryResource.new(entry).to_h } }
            end

            def budget_params
              params.permit(:workflow_id, :measure, :mode, :limit_value)
            end
          end
        end
      end
    end
  end
end
