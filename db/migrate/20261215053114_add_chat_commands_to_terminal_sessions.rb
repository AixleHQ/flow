# frozen_string_literal: true

class AddChatCommandsToTerminalSessions < ActiveRecord::Migration[8.1]
  def change
    add_column :terminal_sessions, :chat_commands, :jsonb, default: [], null: false
  end
end
