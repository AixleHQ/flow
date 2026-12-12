# frozen_string_literal: true

# Stamps files_digest on pre-existing custom tools so serving's fail-closed
# check doesn't hide them. Mirrors Tool#compute_files_digest and
# ToolFile#file_identity at the time of this migration (inline copy:
# migrations must not depend on app code that keeps evolving). No file stored
# before this carries a SHA-256, so each binary is pinned by its object's id.
class BackfillToolFilesDigests < ActiveRecord::Migration[8.1]
  class MigrationTool < ActiveRecord::Base
    self.table_name = "tools"
  end

  class MigrationToolFile < ActiveRecord::Base
    self.table_name = "tool_files"
  end

  def up
    MigrationTool.reset_column_information
    MigrationTool.where(source: "db").find_each do |tool|
      files = MigrationToolFile.where(tool_id: tool.id).sort_by(&:path)
      entries = files.map { |file| [ file.path, file.content, identity(file.file_data) ] }
      tool.update_columns(files_digest: Digest::SHA256.hexdigest(JSON.dump(entries)))
    end
  end

  def down
    MigrationTool.where(source: "db").update_all(files_digest: nil)
  end

  private

  def identity(file_data)
    data = file_data.presence && JSON.parse(file_data)
    return nil unless data

    sha256 = data.dig("metadata", "sha256")
    sha256 ? "sha256:#{sha256}" : "id:#{data['id']}"
  end
end
