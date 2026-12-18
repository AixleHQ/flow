# frozen_string_literal: true

# A task's journey and the Column map read column_transitions. Deleting a
# column used to erase its transitions; now they stay, with the column id set
# to null ("Deleted column").
class KeepTransitionsOfDeletedColumns < ActiveRecord::Migration[8.1]
  def up
    remove_foreign_key :column_transitions, column: :from_column_id
    remove_foreign_key :column_transitions, column: :to_column_id
    add_foreign_key :column_transitions, :board_columns, column: :from_column_id, on_delete: :nullify
    add_foreign_key :column_transitions, :board_columns, column: :to_column_id, on_delete: :nullify
    change_column_null :column_transitions, :to_column_id, true
    add_index :column_transitions, %i[to_column_id created_at]
    remove_index :column_transitions, :to_column_id
  end

  def down
    add_index :column_transitions, :to_column_id
    remove_index :column_transitions, %i[to_column_id created_at]
    deleted = exec_delete("DELETE FROM column_transitions WHERE to_column_id IS NULL")
    say "deleted #{deleted} transitions into deleted columns"
    change_column_null :column_transitions, :to_column_id, false
    remove_foreign_key :column_transitions, column: :from_column_id
    remove_foreign_key :column_transitions, column: :to_column_id
    add_foreign_key :column_transitions, :board_columns, column: :from_column_id, on_delete: :cascade
    add_foreign_key :column_transitions, :board_columns, column: :to_column_id, on_delete: :cascade
  end
end
