# frozen_string_literal: true

# Each board gets a key (2–5 letters or digits, unique in its project) for its
# URL and for agents, and a lock_version for board edits. Every existing board
# becomes "Default", key DEF: a one-board project never shows either.
class AddKeyToBoards < ActiveRecord::Migration[8.1]
  def up
    add_column :boards, :key, :string
    add_column :boards, :lock_version, :integer, null: false, default: 0

    renamed = exec_update("UPDATE boards SET name = 'Default', key = 'DEF'")
    say "named #{renamed} boards Default with the key DEF"
  end

  def down
    remove_column :boards, :lock_version
    remove_column :boards, :key
  end
end
