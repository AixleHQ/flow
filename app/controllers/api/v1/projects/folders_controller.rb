# frozen_string_literal: true

module Api
  module V1
    module Projects
      class FoldersController < Api::V1::Projects::ApplicationController
        include FolderErrorRendering

        # @summary Create a folder in the project's Assets folder view
        def create
          folder = folder_service.create!(params.require(:folder).require(:path))
          render json: FolderResource.new(folder).to_h, status: :created
        end

        # @summary Rename or move a folder (and cascade to its contents)
        def relocate
          result = folder_service.relocate!(from_path: params.require(:from_path), to_path: params.require(:to_path))
          render json: DeepKeyCamelizer.call(result)
        end

        # @summary Delete a folder — only when empty, unless `recursive` is set
        def destroy
          result = folder_service.destroy!(path: params.require(:path), recursive: recursive_param)
          render json: DeepKeyCamelizer.call(result)
        end

        private

        def folder_service
          FolderService.new(scope: current_project, actor: current_user)
        end

        def recursive_param
          ActiveModel::Type::Boolean.new.cast(params[:recursive])
        end
      end
    end
  end
end
