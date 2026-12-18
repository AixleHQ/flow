# frozen_string_literal: true

# The board a person last opened in a project: /board without a key and a
# Column map node open it.
class CreateBoardVisits < ActiveRecord::Migration[8.1]
  def change
    create_table :board_visits do |t|
      t.references :user, null: false, index: false, foreign_key: { on_delete: :cascade }
      t.references :board, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :visited_at, null: false
    end
    add_index :board_visits, %i[user_id board_id], unique: true
  end
end
