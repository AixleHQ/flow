# frozen_string_literal: true

# A chat channel connection may now bind to one project instead of the whole
# company (docs/design/shared-chat-workspaces.md §6.4, decisions 15 & 25,
# superseded 2026-12-03). The column is nullable and defaults to null, so a
# company-wide connection stays company-wide and old and new code coexist through
# the rolling deploy.
#
# Before this change a company could connect a workspace for only one project at
# a time (decision 25), yet its channels were still recorded company-wide. Those
# legacy project installs are backfilled: where a company's only active install
# of a workspace is a project install, its channels bind to that project, so they
# keep serving exactly the project they already did instead of widening to every
# project of the company.
class AddProjectToChatChannelConnections < ActiveRecord::Migration[8.1]
  def up
    add_column :chat_channel_connections, :project_id, :bigint
    add_index :chat_channel_connections, :project_id
    add_foreign_key :chat_channel_connections, :projects, on_delete: :cascade

    backfill_legacy_project_installs

    remove_index :chat_channel_connections, name: "idx_on_chat_conversation_id_company_id_df284b3410"
    add_index :chat_channel_connections, %i[chat_conversation_id company_id project_id], unique: true,
              nulls_not_distinct: true, name: "idx_chat_channel_connections_conversation_company_project"
  end

  # Deterministic: a connection is narrowed only when its company runs a single
  # active install of the channel's workspace and that install is a project one.
  # The old unique index allowed at most one connection per (conversation,
  # company), so narrowing never collides with the new index.
  def backfill_legacy_project_installs
    execute(<<~SQL.squish)
      UPDATE chat_channel_connections cc
      SET project_id = sole.project_id
      FROM (
        SELECT company_id, chat_workspace_id, MIN(project_id) AS project_id
        FROM integrations
        WHERE status = 'active' AND chat_workspace_id IS NOT NULL
        GROUP BY company_id, chat_workspace_id
        HAVING COUNT(*) = 1 AND bool_and(project_id IS NOT NULL)
      ) sole
      JOIN chat_conversations conv ON conv.chat_workspace_id = sole.chat_workspace_id
      WHERE cc.chat_conversation_id = conv.id
        AND cc.company_id = sole.company_id
        AND cc.project_id IS NULL
    SQL
  end

  def down
    remove_index :chat_channel_connections, name: "idx_chat_channel_connections_conversation_company_project"
    add_index :chat_channel_connections, %i[chat_conversation_id company_id], unique: true,
              name: "idx_on_chat_conversation_id_company_id_df284b3410"

    remove_foreign_key :chat_channel_connections, :projects
    remove_column :chat_channel_connections, :project_id
  end
end
