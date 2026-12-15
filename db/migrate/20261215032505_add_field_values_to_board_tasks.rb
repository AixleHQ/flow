# frozen_string_literal: true

class AddFieldValuesToBoardTasks < ActiveRecord::Migration[8.1]
  def change
    add_column :board_tasks, :field_values, :jsonb, null: false, default: {}
    add_check_constraint :board_tasks, "jsonb_typeof(field_values) = 'object'", name: "board_tasks_field_values_object"
  end
end
