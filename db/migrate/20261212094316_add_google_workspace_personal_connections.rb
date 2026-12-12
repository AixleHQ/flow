# frozen_string_literal: true

# A company's own Google OAuth client, through which its people connect their own
# Workspace accounts (docs/design/google-personal-connections.md §5).
class AddGoogleWorkspacePersonalConnections < ActiveRecord::Migration[8.1]
  def change
    add_reference :oauth_clients, :integration, foreign_key: { on_delete: :cascade }, index: false

    remove_index :oauth_clients, name: "index_oauth_clients_on_issuer_and_client_id"
    add_index :oauth_clients, %i[issuer client_id], unique: true,
                                                    where: "mcp_server_id IS NULL AND integration_id IS NULL",
                                                    name: "index_oauth_clients_on_issuer_and_client_id"
    add_index :oauth_clients, :integration_id, unique: true, where: "integration_id IS NOT NULL"
    add_check_constraint :oauth_clients, "mcp_server_id IS NULL OR integration_id IS NULL",
                         name: "oauth_clients_one_owner"

    add_index :integrations, :company_id, unique: true,
                                          where: "provider = 'google_workspace' AND project_id IS NULL",
                                          name: "index_integrations_one_google_workspace_per_company"

    add_column :user_token_issuances, :scopes, :string, array: true
  end
end
