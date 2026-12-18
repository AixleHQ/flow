# frozen_string_literal: true

module Api
  module V1
    module Projects
      # A project's boards by key. Each board is a named, ordered selection of
      # the project's columns (docs/design/multi-boards.md).
      class BoardsController < ApplicationController
        def index
          boards = current_project.boards.in_order
          render json: boards.map { |board| BoardResource.new(board, params: { include_columns: true }).to_h }
        end

        def show
          render json: BoardResource.new(board, params: { include_columns: true, include_orphans: true }).to_h
        end

        def create
          created = compose.create!(name: params.require(:name), key: params[:key],
                                    column_ids: params[:column_ids], new_columns: new_columns)
          render json: BoardResource.new(created, params: { include_columns: true }).to_h, status: :created
        end

        def update
          updated = compose.update!(board, version: params.require(:version), name: params[:name], key: params[:key],
                                           column_ids: params[:column_ids], new_columns: new_columns)
          render json: BoardResource.new(updated, params: { include_columns: true }).to_h
        end

        def destroy
          Boards::Destroy.new(board, actor: current_user).call
          head :no_content
        end

        private

        def board
          @board ||= Boards::Resolver.new(current_project).require!(params[:key])
        end

        def compose
          Boards::Compose.new(current_project, actor: current_user, source: "ui")
        end

        def new_columns
          return nil unless params.key?(:new_columns)

          Array(params[:new_columns]).map { |c| c.permit(:name, :purpose).to_h }
        end
      end
    end
  end
end
