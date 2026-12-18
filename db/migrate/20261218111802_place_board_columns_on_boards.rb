# frozen_string_literal: true

# A column belongs to the project; a board holds an ordered selection of the
# project's columns through placements. Each column starts on the board it was
# on, at the same position.
class PlaceBoardColumnsOnBoards < ActiveRecord::Migration[8.1]
  def up
    add_reference :board_columns, :project, foreign_key: { on_delete: :cascade }
    execute(<<~SQL.squish)
      UPDATE board_columns SET project_id = boards.project_id FROM boards WHERE boards.id = board_columns.board_id
    SQL

    create_table :board_column_placements do |t|
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.references :board, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :board_column, null: false, foreign_key: { on_delete: :cascade }
      t.integer :position, null: false
      t.timestamps
    end
    add_index :board_column_placements, %i[board_id board_column_id], unique: true
    add_index :board_column_placements, %i[board_id position], unique: true

    placed = exec_update(<<~SQL.squish)
      INSERT INTO board_column_placements (project_id, board_id, board_column_id, position, created_at, updated_at)
      SELECT boards.project_id, board_columns.board_id, board_columns.id, board_columns.position, NOW(), NOW()
      FROM board_columns JOIN boards ON boards.id = board_columns.board_id
    SQL
    say "placed #{placed} columns on their boards"
  end

  def down
    drop_table :board_column_placements
    remove_reference :board_columns, :project, foreign_key: true
  end
end
