# frozen_string_literal: true

# Google Workspace & Cloud (docs/design/google-integration.md §7): the roles of a project's
# Google integration, the record of every token handed out, and a role as one more kind of
# entry in a step's or a workflow's resource list.
class CreateGoogleAccess < ActiveRecord::Migration[8.1]
  LINK_KINDS = %w[tool_id skill_id mcp_server_id asset_id repository_id config_item_id aws_oidc_role_id
                  integration_id project_tracker_id].freeze

  def up
    create_table :google_roles do |t|
      t.references :integration, null: false, foreign_key: { on_delete: :cascade }
      t.string :name, null: false
      t.string :kind, null: false, default: "service_account"
      t.string :scopes, array: true, null: false, default: []
      t.string :workload_identity_provider
      t.string :service_account_email
      t.integer :token_lifetime_seconds, null: false, default: 3600
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.index %i[integration_id name], unique: true
      t.check_constraint "kind IN ('service_account')", name: "google_roles_kind"
      t.check_constraint "token_lifetime_seconds BETWEEN 900 AND 3600", name: "google_roles_token_lifetime"
      t.check_constraint "cardinality(scopes) > 0", name: "google_roles_scopes_present"
    end

    create_table :google_credential_issuances do |t|
      t.references :google_role, foreign_key: { on_delete: :nullify }
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.references :terminal_session, foreign_key: { on_delete: :cascade }
      t.references :step_run, foreign_key: { on_delete: :nullify }
      t.references :user, foreign_key: { on_delete: :nullify }
      t.string :role_name, null: false
      t.string :kind, null: false
      t.string :account_email, null: false
      t.string :scopes, array: true, null: false, default: []
      t.string :subject
      t.string :jti
      t.text :encrypted_access_token, null: false
      t.datetime :expires_at, null: false
      t.datetime :created_at, null: false
      t.index %i[project_id created_at], name: "index_google_issuances_on_project_and_created_at"
    end

    %i[step_resource_links workflow_resource_links].each do |table|
      add_reference table, :google_role, foreign_key: { on_delete: :cascade }, index: false
      owner = table == :step_resource_links ? :step_id : :workflow_id
      add_index table, [ owner, :google_role_id ], unique: true, where: "google_role_id IS NOT NULL"
      add_index table, :google_role_id, where: "google_role_id IS NOT NULL"
      replace_one_resource_check(table, LINK_KINDS + %w[google_role_id])
    end
  end

  def down
    %i[step_resource_links workflow_resource_links].each do |table|
      execute "DELETE FROM #{table} WHERE google_role_id IS NOT NULL"
      replace_one_resource_check(table, LINK_KINDS)
      remove_reference table, :google_role, foreign_key: true, index: false
    end
    drop_table :google_credential_issuances
    drop_table :google_roles
  end

  private

  def replace_one_resource_check(table, columns)
    remove_check_constraint table, name: "#{table}_one_resource"
    add_check_constraint table, "num_nonnulls(#{columns.join(', ')}) = 1", name: "#{table}_one_resource"
  end
end
