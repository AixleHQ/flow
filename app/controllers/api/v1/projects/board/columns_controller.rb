# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        class ColumnsController < Board::ApplicationController
          def index
            columns = current_board.board_columns.with_tasks_count.includes(column_workflow_binding: :workflow)
                                   .order(:position)
            render json: columns.map { |c| BoardColumnResource.new(c).to_h }
          end

          def show
            column = current_board.board_columns.find(params[:id])
            render json: BoardColumnResource.new(column).to_h
          end

          def create
            column = current_board.board_columns.build(column_params)
            column.save!
            render json: BoardColumnResource.new(column).to_h, status: :created
          end

          def update
            column = current_board.board_columns.find(params[:id])
            permitted = params.expect(board_column: [ :name, :purpose, { budget: TaskBudgets::Limits::BUDGET_FIELDS } ])
            ActiveRecord::Base.transaction do
              column.update!(permitted.slice(:name, :purpose))
              apply_budget(column, permitted[:budget]) if permitted.key?(:budget)
            end
            render json: BoardColumnResource.new(column).to_h
          rescue TaskBudgets::Invalid => e
            render_refusal(:unprocessable_entity, "invalid_budget", e.message, legacy_as: :errors)
          end

          def destroy
            column = current_board.board_columns.find(params[:id])
            column.destroy!
            compact_positions(current_board)
            head :no_content
          rescue ActiveRecord::RecordNotDestroyed => e
            messages = e.record.errors.full_messages
            render_api_error(:unprocessable_entity, "not_destroyed", messages.to_sentence,
                             details: { fields: e.record.errors.to_hash }, legacy: { errors: messages })
          end

          # @summary Reorder board columns
          def reorder
            # The board settings dialog sends a partial list whenever a column
            # appears while it is open or a create in the same save fails; the
            # columns it left out keep their relative order after the named ones.
            ActiveRecord::Base.transaction do
              Positions.reorder!(current_board.board_columns, params[:column_ids])
              current_board.update_column(:preset_origin, nil) if current_board.preset_origin.present?
            end

            reordered = current_board.board_columns.reload.with_tasks_count.includes(column_workflow_binding: :workflow)
                                     .order(:position)
            render json: reordered.map { |c| BoardColumnResource.new(c).to_h }
          end

          private

          def apply_budget(column, budget)
            TaskBudgets::Defaults.replace_for_column!(
              project: current_project, column: column, limits: budget.to_h.symbolize_keys
            )
          end

          def column_params
            params.require(:board_column).permit(:name, :purpose)
          end

          def compact_positions(board)
            Positions.compact!(board.board_columns)
          end
        end
      end
    end
  end
end
