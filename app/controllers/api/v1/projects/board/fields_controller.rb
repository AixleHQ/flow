# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        # The fields the project's tasks carry (docs/design/board-task-fields.md).
        class FieldsController < Board::ApplicationController
          def index
            render json: current_project.board_fields.map { |field| BoardFieldResource.new(field).to_h }
          end

          def create
            field = current_project.board_fields.build(field_params)
            if field.save
              render json: BoardFieldResource.new(field).to_h, status: :created
            else
              render json: { errors: field.errors.full_messages }, status: :unprocessable_entity
            end
          end

          def update
            field = current_project.board_fields.find(params[:id])
            if field.update(field_params)
              render json: BoardFieldResource.new(field).to_h
            else
              render json: { errors: field.errors.full_messages }, status: :unprocessable_entity
            end
          end

          def destroy
            current_project.board_fields.find(params[:id]).destroy!
            head :no_content
          end

          # @summary Reorder board fields
          def reorder
            Positions.reorder!(current_project.board_fields, params[:field_ids])
            render json: current_project.board_fields.reload.map { |field| BoardFieldResource.new(field).to_h }
          end

          private

          def field_params
            params.expect(board_field: [ :key, :label, :field_type, :description, { options: [] } ])
          end
        end
      end
    end
  end
end
