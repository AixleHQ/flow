# frozen_string_literal: true

# Who created a task, so a comment on it reaches its creator (docs/design/notifications.md §9).
# Tasks created before this column have none.
class AddCreatedByToBoardTasks < ActiveRecord::Migration[8.1]
  def change
    add_reference :board_tasks, :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
  end
end
