# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        module Task
          class BudgetsController < Task::ApplicationController
            def update
              row = TaskBudgets::Overrides.apply_body!(task: current_task, body: request_body)
              render json: TaskBudgetResource.new(row).to_h
            rescue TaskBudgets::Invalid => e
              render json: { errors: [ e.message ] }, status: :unprocessable_entity
            end

            private

            # What the request carries besides the route's own parameters (project, task, format).
            def request_body
              params.to_unsafe_h.except(*request.path_parameters.keys.map(&:to_s))
            end
          end
        end
      end
    end
  end
end
