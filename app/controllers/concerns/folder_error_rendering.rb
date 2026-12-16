# frozen_string_literal: true

# How the folder endpoints, project and company, answer a refused folder change.
module FolderErrorRendering
  extend ActiveSupport::Concern

  included do
    rescue_from FolderService::InvalidPathError do |error|
      render_api_error(:unprocessable_entity, "invalid_path", error.message, legacy: { error: error.message })
    end
    rescue_from FolderService::CollisionError do |error|
      render_api_error(:unprocessable_entity, "path_taken", error.message, legacy: { error: error.message })
    end
    rescue_from FolderService::NotEmptyError do |error|
      render_api_error(:unprocessable_entity, "folder_not_empty", error.message,
                       details: { itemCount: error.item_count },
                       legacy: { error: error.message, itemCount: error.item_count })
    end
  end
end
