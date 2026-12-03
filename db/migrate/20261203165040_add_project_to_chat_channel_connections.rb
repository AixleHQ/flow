# frozen_string_literal: true

# A chat channel connection may now bind to one project instead of the whole
# company (docs/design/shared-chat-workspaces.md §6.4, decisions 15 & 25,
# superseded 2026-12-03). The column is nullable and defaults to null, so every
# existing connection stays company-wide and old and new code coexist through
# the rolling deploy.
class AddProjectToChatChannelConnections < ActiveRecord::Migration[8.1]
  def up
    add_column :chat_channel_connections, :project_id, :bigint
    add_index :chat_channel_connections, :project_id
    add_foreign_key :chat_channel_connections, :projects, on_delete: :cascade

    remove_index :chat_channel_connections, name: "idx_on_chat_conversation_id_company_id_df284b3410"
    add_index :chat_channel_connections, %i[chat_conversation_id company_id project_id], unique: true,
              nulls_not_distinct: true, name: "idx_chat_channel_connections_conversation_company_project"
  end

  def down
    remove_index :chat_channel_connections, name: "idx_chat_channel_connections_conversation_company_project"
    add_index :chat_channel_connections, %i[chat_conversation_id company_id], unique: true,
              name: "idx_on_chat_conversation_id_company_id_df284b3410"

    remove_foreign_key :chat_channel_connections, :projects
    remove_column :chat_channel_connections, :project_id
  end
end
