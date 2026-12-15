# frozen_string_literal: true

class CreateBoardFields < ActiveRecord::Migration[8.1]
  def change
    create_table :board_fields do |t|
      t.references :board, null: false, foreign_key: { on_delete: :cascade }
      t.string :key, null: false
      t.string :label, null: false
      t.string :field_type, null: false
      t.jsonb :options, null: false, default: []
      t.text :description
      t.integer :position, null: false
      t.timestamps
    end

    add_index :board_fields, %i[board_id key], unique: true
    add_check_constraint :board_fields, "key ~ '^[a-z][a-z0-9_]{0,39}$'", name: "board_fields_key_format"
    add_check_constraint :board_fields, "field_type IN ('text', 'number', 'date', 'enum')",
                         name: "board_fields_field_type"
    add_check_constraint :board_fields, "jsonb_typeof(options) = 'array'", name: "board_fields_options_array"
  end
end
