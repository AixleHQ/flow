# frozen_string_literal: true

# How the folder endpoints, project and company, answer a refused folder change.
module FolderErrorRendering
  extend ActiveSupport::Concern

  included do
    rescue_from FolderService::InvalidPathError do |error|
      render_json_error(:unprocessable_content, "invalid_path", error.message)
    end
    rescue_from FolderService::CollisionError do |error|
      render_json_error(:unprocessable_content, "path_taken", error.message)
    end
    rescue_from FolderService::NotEmptyError do |error|
      render_json_error(:unprocessable_content, "folder_not_empty", error.message,
                        details: { itemCount: error.item_count })
    end
  end
end
