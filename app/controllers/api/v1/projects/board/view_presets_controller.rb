# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Board
        class ViewPresetsController < Board::ApplicationController
          FILTER_KEYS = %i[assignee_id assignee_team_id epic_id task_type priority search no_board archived].freeze

          def index
            presets = current_project.board_view_presets.visible_to(current_user).order(:name)
            render json: presets.map { |p| BoardViewPresetResource.new(p).to_h }
          end

          def create
            preset = current_project.board_view_presets.build(preset_params)
            preset.user = current_user
            preset.save!
            render json: BoardViewPresetResource.new(preset).to_h, status: :created
          end

          def destroy
            preset = current_project.board_view_presets.find(params[:id])
            unless preset.user_id == current_user.id
              head :forbidden
              return
            end
            preset.destroy!
            head :no_content
          end

          private

          def preset_params
            p = params.require(:board_view_preset)
            filters = p[:filters]
            filters = if filters.is_a?(ActionController::Parameters)
              filters.permit(*FILTER_KEYS, tags: [], board_ids: [], column_ids: [], fields: {}).to_h
            else
              (filters || {}).slice(*FILTER_KEYS.map(&:to_s), "tags", "board_ids", "column_ids", "fields")
            end
            p.permit(:name, :shared).merge(filters: filters)
          end
        end
      end
    end
  end
end
