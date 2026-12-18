# frozen_string_literal: true

# Tasks, task fields, saved views and activity belong to the project, not to
# one board. This step fills project_id from the board; MoveBoardRecordsToProjects
# constrains it and drops board_id.
class AddProjectToBoardRecords < ActiveRecord::Migration[8.1]
  TABLES = %i[board_tasks board_fields board_view_presets board_activities].freeze

  def up
    TABLES.each do |table|
      add_reference table, :project, index: false, foreign_key: { on_delete: :cascade }
      filled = exec_update(<<~SQL.squish)
        UPDATE #{table} SET project_id = boards.project_id FROM boards WHERE boards.id = #{table}.board_id
      SQL
      say "filled the project of #{filled} #{table} rows"
    end
  end

  def down
    TABLES.each { |table| remove_reference table, :project, index: false, foreign_key: true }
  end
end
