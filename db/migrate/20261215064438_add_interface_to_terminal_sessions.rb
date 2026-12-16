# frozen_string_literal: true

class AddInterfaceToTerminalSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :terminal_sessions, :interface, :string, default: "terminal", null: false
  end
end
