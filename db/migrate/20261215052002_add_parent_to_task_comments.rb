# frozen_string_literal: true

# A reply names the comment that starts its thread (docs/design/task-comment-mentions.md §3).
class AddParentToTaskComments < ActiveRecord::Migration[8.1]
  def change
    add_reference :task_comments, :parent, foreign_key: { to_table: :task_comments, on_delete: :cascade }
  end
end
