# frozen_string_literal: true

module Api
  module V1
    module Projects
      class BoardController < ApplicationController
        def show
          render json: BoardResource.new(resolved_board, params: { include_columns: true }).to_h
        end

        def create
          if current_project.boards.exists?
            return render_json_error(:unprocessable_content, "board_exists", "This project already has a board")
          end

          if params[:board][:preset].present?
            create_from_preset
          else
            board = ::Board.create_from_columns(project: current_project, columns: [])
            render json: BoardResource.new(board).to_h, status: :created
          end
        end

        def update
          board = resolved_board
          board = Boards::Compose.new(current_project, actor: current_user)
                                 .update!(board, version: board.lock_version, name: board_params[:name])
          render json: BoardResource.new(board).to_h
        end

        def destroy
          Boards::Destroy.new(resolved_board, actor: current_user).call
          head :no_content
        end

        private

        def create_from_preset
          preset_key = params[:board][:preset]
          unless BoardPresets.valid?(preset_key)
            render_json_error(:unprocessable_content, "invalid_preset", "Invalid preset key")
            return
          end

          board = ::Board.create_from_preset(project: current_project, preset_key: preset_key)
          render json: BoardResource.new(board).to_h, status: :created
        end

        # `board` names the board by key (`?board=DEV`); on create and update it is
        # the attributes object instead, which names none.
        def resolved_board
          key = params[:board]
          Boards::Resolver.new(current_project).require!(key.is_a?(String) ? key : nil)
        end

        def board_params
          params.require(:board).permit(:name)
        end
      end
    end
  end
end
