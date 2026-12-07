# frozen_string_literal: true

# Items about a task deleted before BoardTask forgot them on delete: each opened "Page not found".
class DeleteInboxItemsOfDeletedTasks < ActiveRecord::Migration[8.1]
  def up
    execute <<~SQL.squish
      DELETE FROM notifications
      WHERE subject_type = 'BoardTask'
        AND NOT EXISTS (SELECT 1 FROM board_tasks WHERE board_tasks.id = notifications.subject_id)
    SQL
  end

  def down; end
end
