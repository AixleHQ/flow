# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        class ColumnsController < Board::ApplicationController
          # @summary List the project's columns, or one board's with `board`
          def index
            board = board_resolver.find(board_key)
            render json: column_list(board).map { |c| BoardColumnResource.new(c).to_h }
          end

          def show
            column = current_project.board_columns.find(params[:id])
            render json: BoardColumnResource.new(column).to_h
          end

          def create
            board = required_board
            column = Boards::Columns.create!(board: board, name: column_params[:name], purpose: column_params[:purpose])
            render json: BoardColumnResource.new(board.ordered_columns.find(column.id)).to_h, status: :created
          end

          def update
            column = current_project.board_columns.find(params[:id])
            permitted = params.expect(board_column: [ :name, :purpose, { budget: TaskBudgets::Limits::BUDGET_FIELDS } ])
            ActiveRecord::Base.transaction do
              Boards::Columns.rename!(column, permitted[:name]) if permitted.key?(:name)
              column.update!(permitted.slice(:purpose))
              apply_budget(column, permitted[:budget]) if permitted.key?(:budget)
            end
            render json: BoardColumnResource.new(column).to_h
          rescue TaskBudgets::Invalid => e
            render_api_error(:unprocessable_entity, "invalid_budget", e.message)
          end

          def destroy
            Boards::Columns.destroy!(current_project.board_columns.find(params[:id]))
            head :no_content
          rescue ActiveRecord::RecordNotDestroyed => e
            messages = e.record.errors.full_messages
            render_api_error(:unprocessable_entity, "not_destroyed", messages.to_sentence,
                             details: { fields: e.record.errors.to_hash })
          end

          # @summary Reorder a board's columns
          def reorder
            board = required_board
            # The board settings dialog sends a partial list whenever a column
            # appears while it is open or a create in the same save fails; the
            # columns it left out keep their relative order after the named ones.
            ActiveRecord::Base.transaction do
              board.reorder_columns!(params[:column_ids])
              board.update_column(:preset_origin, nil) if board.preset_origin.present?
            end

            render json: column_list(board).map { |c| BoardColumnResource.new(c).to_h }
          end

          private

          def column_list(board)
            columns = board ? board.ordered_columns : project_columns
            columns.with_tasks_count.preload(:boards, column_workflow_binding: :workflow)
          end

          def project_columns
            columns = current_project.board_columns.in_project_order
            board_resolver.boards.one? ? columns.with_first_position : columns
          end

          def apply_budget(column, budget)
            TaskBudgets::Defaults.replace_for_column!(
              project: current_project, column: column, limits: budget.to_h.symbolize_keys
            )
          end

          def column_params
            params.require(:board_column).permit(:name, :purpose)
          end
        end
      end
    end
  end
end
