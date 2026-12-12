# frozen_string_literal: true

# ToolFile — file to mount into container at tool execution time.
# Supports both text content (legacy `content` column) and binary files via Shrine (S3).
# When `file` attachment is present, it takes precedence over `content`.
class ToolFile < ApplicationRecord
  include ToolFileUploader::Attachment(:file)

  PATH_FORMAT = %r{\A/workspace/.+\z}

  belongs_to :tool

  validates :path, presence: true,
                   format: { with: PATH_FORMAT, message: "must start with /workspace/" },
                   uniqueness: { scope: :tool_id, message: "already exists for this tool" }
  validate :content_or_file_present
  after_save :restamp_tool
  after_destroy :restamp_tool, unless: :destroyed_by_association
  # The tool form posts multipart (it may carry an upload), and multipart form
  # encoding turns every newline in a text value into CRLF. Kept as sent, a
  # script's shebang line ends in "\r" and no longer runs.
  before_validation { self.content = content.gsub("\r\n", "\n") if content&.include?("\r\n") }

  def binary?
    file.present?
  end

  def text_content
    content.presence || (file && file.read)
  end

  # What pins a binary in Tool#files_digest: the SHA-256 of its bytes taken at
  # upload, or, for a file stored before uploads were hashed, the stored
  # object's id (objects are never overwritten, see ToolFileUploader).
  def file_identity
    return nil unless binary?

    file.metadata["sha256"] ? "sha256:#{file.metadata['sha256']}" : "id:#{file.id}"
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[path created_at updated_at]
  end

  private

  def restamp_tool
    tool.stamp_files_digest! if tool&.db_source?
  end

  def content_or_file_present
    return if content.present? || file.present?

    errors.add(:base, "must have either content or file")
  end
end
