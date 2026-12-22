# This file is auto-generated from the current state of the database. Instead
# of editing this file, please use the migrations feature of Active Record to
# incrementally modify your database, and then regenerate this schema definition.
#
# This file is the source Rails uses to define your schema when running `bin/rails
# db:schema:load`. When creating a new database, `bin/rails db:schema:load` tends to
# be faster and is potentially less error prone than running all of your
# migrations from scratch. Old migrations may fail to apply correctly if those
# migrations use external dependencies or application code.
#
# It's strongly recommended that you check this file into your version control system.

ActiveRecord::Schema[8.1].define(version: 2026_12_22_174346) do
  # These are extensions that must be enabled in order to support this database
  enable_extension "citext"
  enable_extension "pg_catalog.plpgsql"

  create_table "act_as_consents", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "project_id", null: false
    t.bigint "company_id", null: false
    t.string "provider", null: false
    t.boolean "in_own_tasks", default: false, null: false
    t.boolean "in_others_tasks", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_act_as_consents_on_company_id"
    t.index ["project_id"], name: "index_act_as_consents_on_project_id"
    t.index ["user_id", "project_id", "provider"], name: "index_act_as_consents_on_user_project_provider", unique: true
    t.index ["user_id"], name: "index_act_as_consents_on_user_id"
  end

  create_table "agencies", force: :cascade do |t|
    t.string "name", null: false
    t.string "slug", null: false
    t.string "state", default: "active", null: false
    t.string "contact_email"
    t.text "notes"
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_agencies_on_created_by_id"
    t.index ["slug"], name: "index_agencies_on_slug", unique: true
  end

  create_table "agency_attachments", force: :cascade do |t|
    t.bigint "agency_id", null: false
    t.bigint "company_id", null: false
    t.datetime "starts_at", null: false
    t.datetime "ends_at"
    t.string "source", null: false
    t.string "ended_reason"
    t.bigint "approved_by_id"
    t.bigint "ended_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agency_id"], name: "index_agency_attachments_on_agency_id"
    t.index ["approved_by_id"], name: "index_agency_attachments_on_approved_by_id"
    t.index ["company_id"], name: "index_agency_attachments_on_company_id"
    t.index ["company_id"], name: "index_agency_attachments_one_live_per_company", unique: true, where: "(ends_at IS NULL)"
    t.index ["ended_by_id"], name: "index_agency_attachments_on_ended_by_id"
    t.check_constraint "ends_at IS NULL OR ends_at >= starts_at", name: "agency_attachments_ends_after_start"
  end

  create_table "agency_client_assignments", force: :cascade do |t|
    t.bigint "agency_membership_id", null: false
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agency_membership_id", "company_id"], name: "index_agency_client_assignments_unique", unique: true
    t.index ["agency_membership_id"], name: "index_agency_client_assignments_on_agency_membership_id"
    t.index ["company_id"], name: "index_agency_client_assignments_on_company_id"
  end

  create_table "agency_client_requests", force: :cascade do |t|
    t.bigint "agency_id", null: false
    t.string "kind", null: false
    t.string "state", default: "pending", null: false
    t.string "email", null: false
    t.string "workspace_name"
    t.bigint "company_id"
    t.bigint "requested_by_id"
    t.bigint "answered_by_id"
    t.datetime "answered_at"
    t.bigint "approved_by_id"
    t.datetime "approved_at"
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agency_id", "state"], name: "index_agency_client_requests_on_agency_id_and_state"
    t.index ["agency_id"], name: "index_agency_client_requests_on_agency_id"
    t.index ["answered_by_id"], name: "index_agency_client_requests_on_answered_by_id"
    t.index ["approved_by_id"], name: "index_agency_client_requests_on_approved_by_id"
    t.index ["company_id", "state"], name: "index_agency_client_requests_on_company_id_and_state"
    t.index ["company_id"], name: "index_agency_client_requests_on_company_id"
    t.index ["requested_by_id"], name: "index_agency_client_requests_on_requested_by_id"
    t.check_constraint "kind::text <> 'proposal'::text OR workspace_name IS NOT NULL", name: "agency_client_requests_proposal_names_workspace"
  end

  create_table "agency_memberships", force: :cascade do |t|
    t.bigint "agency_id", null: false
    t.bigint "user_id", null: false
    t.string "role", default: "member", null: false
    t.string "client_role", default: "employee", null: false
    t.boolean "all_clients", default: false, null: false
    t.string "state", default: "invited", null: false
    t.string "runtime_order", default: [], null: false, array: true
    t.string "position"
    t.string "preferred_agent_language", default: "en", null: false
    t.bigint "invited_by_id"
    t.datetime "invited_at"
    t.datetime "accepted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agency_id", "user_id"], name: "index_agency_memberships_on_agency_id_and_user_id", unique: true
    t.index ["agency_id"], name: "index_agency_memberships_on_agency_id"
    t.index ["invited_by_id"], name: "index_agency_memberships_on_invited_by_id"
    t.index ["user_id"], name: "index_agency_memberships_on_user_id"
  end

  create_table "agency_own_workspaces", force: :cascade do |t|
    t.bigint "agency_id", null: false
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["agency_id"], name: "index_agency_own_workspaces_on_agency_id"
    t.index ["company_id"], name: "index_agency_own_workspaces_on_company_id", unique: true
  end

  create_table "agent_credentials", force: :cascade do |t|
    t.string "agent_type", null: false
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.text "encrypted_config_data", null: false
    t.datetime "expires_at"
    t.datetime "last_used_at"
    t.jsonb "metadata", default: {}
    t.string "refresh_error"
    t.integer "refresh_failure_count", default: 0, null: false
    t.string "refresh_lease_token"
    t.datetime "refresh_lease_until"
    t.string "status", default: "active", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.datetime "quota_exhausted_until"
    t.bigint "agency_id"
    t.index ["agency_id"], name: "index_agent_credentials_on_agency_id"
    t.index ["agent_type"], name: "index_agent_credentials_on_agent_type"
    t.index ["company_id"], name: "index_agent_credentials_on_company_id"
    t.index ["status", "expires_at"], name: "index_agent_credentials_on_status_and_expires_at"
    t.index ["user_id", "agency_id", "agent_type"], name: "index_agent_credentials_on_user_agency_agent", unique: true, where: "(agency_id IS NOT NULL)"
    t.index ["user_id", "company_id", "agent_type"], name: "index_agent_credentials_on_user_company_agent", unique: true
    t.index ["user_id"], name: "index_agent_credentials_on_user_id"
    t.check_constraint "num_nonnulls(company_id, agency_id) = 1", name: "agent_credentials_one_owner"
  end

  create_table "agents", force: :cascade do |t|
    t.datetime "archived_at"
    t.text "communication_style"
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.integer "current_version_number", default: 0, null: false
    t.string "icon"
    t.string "name", null: false
    t.text "persona", null: false
    t.text "principles"
    t.bigint "project_id"
    t.bigint "scope_id", null: false
    t.string "scope_type", null: false
    t.string "source", default: "custom", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_agents_on_company_id"
    t.index ["project_id"], name: "index_agents_on_project_id"
    t.index ["scope_type", "scope_id", "name"], name: "index_agents_on_scope_type_and_scope_id_and_name", unique: true, where: "(archived_at IS NULL)"
    t.index ["scope_type", "scope_id"], name: "index_agents_on_scope_type_and_scope_id"
  end

  add_check_constraint "agents", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL", name: "agents_tenant_columns", validate: false

  create_table "asset_versions", force: :cascade do |t|
    t.bigint "asset_id", null: false
    t.string "content_type"
    t.datetime "created_at", null: false
    t.text "file_data"
    t.bigint "file_size"
    t.string "source", default: "upload", null: false
    t.datetime "updated_at", null: false
    t.bigint "uploaded_by_id"
    t.integer "version", default: 1, null: false
    t.index ["asset_id", "version"], name: "index_asset_versions_on_asset_id_and_version", unique: true
    t.index ["asset_id"], name: "index_asset_versions_on_asset_id"
  end

  create_table "assets", force: :cascade do |t|
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.datetime "deleted_at"
    t.string "folder"
    t.string "name", null: false
    t.bigint "project_id"
    t.boolean "public", default: false
    t.string "public_token"
    t.datetime "reviewed_at"
    t.bigint "scope_id", null: false
    t.string "scope_type", null: false
    t.datetime "shared_at"
    t.bigint "shared_by_id"
    t.bigint "shared_in_session_id"
    t.string "status", default: "active", null: false
    t.bigint "step_run_id"
    t.string "tags", default: [], array: true
    t.bigint "terminal_session_id"
    t.datetime "updated_at", null: false
    t.index "scope_type, scope_id, COALESCE(folder, ''::character varying), name", name: "index_assets_on_scope_folder_name", unique: true, where: "(deleted_at IS NULL)"
    t.index ["company_id"], name: "index_assets_on_company_id"
    t.index ["created_by_id"], name: "index_assets_on_created_by_id"
    t.index ["deleted_at"], name: "index_assets_on_deleted_at"
    t.index ["project_id"], name: "index_assets_on_project_id"
    t.index ["public_token"], name: "index_assets_on_public_token", unique: true, where: "(public_token IS NOT NULL)"
    t.index ["scope_type", "scope_id"], name: "index_assets_on_scope_type_and_scope_id"
    t.index ["shared_by_id"], name: "index_assets_on_shared_by_id", where: "(shared_by_id IS NOT NULL)"
    t.index ["shared_in_session_id"], name: "index_assets_on_shared_in_session_id", where: "(shared_in_session_id IS NOT NULL)"
    t.index ["status"], name: "index_assets_on_status"
    t.index ["step_run_id"], name: "index_assets_on_step_run_id", where: "(step_run_id IS NOT NULL)"
    t.index ["terminal_session_id"], name: "index_assets_on_terminal_session_id"
  end

  add_check_constraint "assets", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL OR scope_type::text = 'Company'::text AND project_id IS NULL AND company_id = scope_id", name: "assets_tenant_columns", validate: false

  create_table "audits", force: :cascade do |t|
    t.string "action"
    t.bigint "associated_id"
    t.string "associated_type"
    t.bigint "auditable_id"
    t.string "auditable_type"
    t.text "audited_changes"
    t.string "comment"
    t.datetime "created_at"
    t.string "remote_address"
    t.string "request_uuid"
    t.bigint "user_id"
    t.string "user_type"
    t.string "username"
    t.integer "version", default: 0
    t.index ["associated_type", "associated_id"], name: "associated_index"
    t.index ["auditable_type", "auditable_id", "version"], name: "auditable_index"
    t.index ["created_at"], name: "index_audits_on_created_at"
    t.index ["request_uuid"], name: "index_audits_on_request_uuid"
    t.index ["user_id", "user_type"], name: "user_index"
  end

  create_table "aws_oidc_credential_issuances", force: :cascade do |t|
    t.bigint "aws_oidc_role_id"
    t.bigint "project_id", null: false
    t.bigint "terminal_session_id"
    t.bigint "step_run_id"
    t.bigint "user_id"
    t.string "role_name", null: false
    t.string "role_arn", null: false
    t.string "subject", null: false
    t.string "jti", null: false
    t.string "access_key_id", null: false
    t.text "encrypted_secrets", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["aws_oidc_role_id"], name: "index_aws_oidc_credential_issuances_on_aws_oidc_role_id"
    t.index ["project_id", "created_at"], name: "index_aws_oidc_issuances_on_project_and_created_at"
    t.index ["project_id"], name: "index_aws_oidc_credential_issuances_on_project_id"
    t.index ["step_run_id"], name: "index_aws_oidc_credential_issuances_on_step_run_id"
    t.index ["terminal_session_id"], name: "index_aws_oidc_credential_issuances_on_terminal_session_id"
    t.index ["user_id"], name: "index_aws_oidc_credential_issuances_on_user_id"
  end

  create_table "aws_oidc_roles", force: :cascade do |t|
    t.bigint "integration_id", null: false
    t.string "name", null: false
    t.string "role_arn", null: false
    t.string "region", null: false
    t.integer "session_duration_seconds", default: 3600, null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_aws_oidc_roles_on_created_by_id"
    t.index ["integration_id", "name"], name: "index_aws_oidc_roles_on_integration_id_and_name", unique: true
    t.index ["integration_id"], name: "index_aws_oidc_roles_on_integration_id"
    t.check_constraint "session_duration_seconds >= 900 AND session_duration_seconds <= 3600", name: "aws_oidc_roles_session_duration"
  end

  create_table "azure_credential_issuances", force: :cascade do |t|
    t.bigint "azure_role_id"
    t.bigint "project_id", null: false
    t.bigint "terminal_session_id"
    t.bigint "step_run_id"
    t.bigint "user_id"
    t.string "role_name", null: false
    t.uuid "tenant_id", null: false
    t.uuid "client_id", null: false
    t.string "resource"
    t.string "subject"
    t.string "jti"
    t.text "encrypted_credential", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["azure_role_id"], name: "index_azure_credential_issuances_on_azure_role_id"
    t.index ["project_id", "created_at"], name: "index_azure_issuances_on_project_and_created_at"
    t.index ["project_id"], name: "index_azure_credential_issuances_on_project_id"
    t.index ["step_run_id"], name: "index_azure_credential_issuances_on_step_run_id"
    t.index ["terminal_session_id"], name: "index_azure_credential_issuances_on_terminal_session_id"
    t.index ["user_id"], name: "index_azure_credential_issuances_on_user_id"
  end

  create_table "azure_devops_deliveries", force: :cascade do |t|
    t.bigint "azure_devops_subscription_id", null: false
    t.datetime "created_at", null: false
    t.string "event_id", null: false
    t.string "event_type"
    t.datetime "received_at", null: false
    t.datetime "updated_at", null: false
    t.index ["azure_devops_subscription_id", "event_id"], name: "idx_ado_deliveries_event", unique: true
    t.index ["azure_devops_subscription_id"], name: "idx_ado_deliveries_subscription"
    t.index ["received_at"], name: "idx_ado_deliveries_received_at"
  end

  create_table "azure_devops_installations", force: :cascade do |t|
    t.jsonb "allowed_project_ids", default: [], null: false
    t.string "app_config_key", default: "default"
    t.datetime "approved_at"
    t.bigint "approved_by_id"
    t.string "client_id", null: false
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.text "encrypted_access_token"
    t.string "error_code"
    t.datetime "last_verified_at"
    t.string "organization_id"
    t.string "organization_slug", null: false
    t.string "service_principal_object_id"
    t.string "status", default: "inactive", null: false
    t.string "tenant_id", null: false
    t.string "token_credential_generation"
    t.datetime "token_expires_at"
    t.string "token_resource"
    t.datetime "updated_at", null: false
    t.string "credential_kind", default: "shared_app", null: false
    t.index ["company_id", "tenant_id", "organization_slug"], name: "idx_ado_installations_identity", unique: true
    t.index ["company_id"], name: "index_azure_devops_installations_on_company_id"
    t.index ["token_expires_at"], name: "idx_ado_installations_token_expiry"
  end

  create_table "azure_devops_operations", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "error_code"
    t.bigint "integration_id", null: false
    t.string "operation", null: false
    t.string "operation_key", null: false
    t.string "request_digest", null: false
    t.jsonb "result", default: {}, null: false
    t.string "state", default: "pending", null: false
    t.string "target_id"
    t.string "target_kind"
    t.bigint "terminal_session_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.index ["created_at"], name: "idx_ado_operations_created_at"
    t.index ["integration_id", "operation_key"], name: "idx_ado_operations_key", unique: true
    t.index ["integration_id"], name: "index_azure_devops_operations_on_integration_id"
  end

  create_table "azure_devops_subscriptions", force: :cascade do |t|
    t.string "azure_project_id"
    t.string "azure_subscription_id"
    t.datetime "created_at", null: false
    t.text "encrypted_password", null: false
    t.string "endpoint_id", null: false
    t.string "error_code"
    t.string "event_type", null: false
    t.bigint "integration_id", null: false
    t.datetime "last_checked_at"
    t.datetime "last_event_at"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.index ["endpoint_id"], name: "index_azure_devops_subscriptions_on_endpoint_id", unique: true
    t.index ["integration_id", "azure_project_id", "event_type"], name: "idx_ado_subscriptions_integration_project_event", unique: true, nulls_not_distinct: true
    t.index ["integration_id"], name: "index_azure_devops_subscriptions_on_integration_id"
  end

  create_table "azure_roles", force: :cascade do |t|
    t.bigint "integration_id", null: false
    t.string "name", null: false
    t.string "kind", default: "app_registration", null: false
    t.uuid "tenant_id", null: false
    t.uuid "client_id", null: false
    t.uuid "subscription_id"
    t.integer "token_lifetime_seconds", default: 3600, null: false
    t.boolean "allow_drafts", default: false, null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_azure_roles_on_created_by_id"
    t.index ["integration_id", "name"], name: "index_azure_roles_on_integration_id_and_name", unique: true
    t.index ["integration_id"], name: "index_azure_roles_on_integration_id"
    t.check_constraint "kind::text = ANY (ARRAY['app_registration'::character varying, 'managed_identity'::character varying]::text[])", name: "azure_roles_kind"
    t.check_constraint "token_lifetime_seconds >= 900 AND token_lifetime_seconds <= 3600", name: "azure_roles_token_lifetime"
  end

  create_table "billing_cancellations", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "user_id"
    t.string "reason"
    t.text "comment"
    t.datetime "cancels_at", null: false
    t.datetime "resumed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "settlement_state"
    t.jsonb "final_usage", default: {}, null: false
    t.string "final_invoice_id"
    t.string "final_invoice_url"
    t.datetime "settled_at"
    t.text "settlement_error"
    t.string "stripe_subscription_id"
    t.datetime "started_at"
    t.datetime "period_started_at"
    t.index ["company_id"], name: "index_billing_cancellations_on_company_id"
    t.index ["user_id"], name: "index_billing_cancellations_on_user_id"
  end

  create_table "bitbucket_installations", force: :cascade do |t|
    t.string "forge_installation_id", null: false
    t.string "forge_environment_id", null: false
    t.string "workspace_uuid", null: false
    t.string "workspace_slug"
    t.string "workspace_name"
    t.bigint "company_id"
    t.bigint "bound_by_id"
    t.datetime "bound_at"
    t.string "status", default: "active", null: false
    t.string "error_code"
    t.text "encrypted_access_token"
    t.datetime "token_expires_at"
    t.datetime "last_invocation_at"
    t.string "app_version"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_bitbucket_installations_on_company_id"
    t.index ["forge_environment_id", "workspace_uuid"], name: "idx_bitbucket_installations_live_workspace", unique: true, where: "((status)::text <> 'uninstalled'::text)"
    t.index ["forge_installation_id"], name: "index_bitbucket_installations_on_forge_installation_id", unique: true
    t.index ["token_expires_at"], name: "index_bitbucket_installations_on_token_expires_at"
  end

  create_table "bitbucket_pairings", force: :cascade do |t|
    t.bigint "bitbucket_installation_id", null: false
    t.string "public_id", null: false
    t.string "secret_digest", null: false
    t.string "account_id", null: false
    t.string "workspace_uuid", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["bitbucket_installation_id"], name: "index_bitbucket_pairings_on_bitbucket_installation_id"
    t.index ["expires_at"], name: "index_bitbucket_pairings_on_expires_at"
    t.index ["public_id"], name: "index_bitbucket_pairings_on_public_id", unique: true
  end

  create_table "board_activities", force: :cascade do |t|
    t.bigint "actor_id"
    t.string "actor_type", null: false
    t.bigint "board_task_id"
    t.datetime "created_at", null: false
    t.string "event_type", null: false
    t.jsonb "metadata", default: {}, null: false
    t.bigint "project_id", null: false
    t.index ["actor_id"], name: "index_board_activities_on_actor_id"
    t.index ["board_task_id", "created_at"], name: "index_board_activities_on_board_task_id_and_created_at"
    t.index ["board_task_id"], name: "index_board_activities_on_board_task_id"
    t.index ["event_type"], name: "index_board_activities_on_event_type"
    t.index ["project_id", "created_at"], name: "index_board_activities_on_project_id_and_created_at"
  end

  create_table "board_column_placements", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.bigint "board_id", null: false
    t.bigint "board_column_id", null: false
    t.integer "position", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["board_column_id"], name: "index_board_column_placements_on_board_column_id"
    t.index ["board_id", "board_column_id"], name: "index_board_column_placements_on_board_id_and_board_column_id", unique: true
    t.index ["board_id", "position"], name: "index_board_column_placements_on_board_id_and_position", unique: true
    t.index ["project_id"], name: "index_board_column_placements_on_project_id"
  end

  create_table "board_columns", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.text "purpose"
    t.datetime "updated_at", null: false
    t.bigint "project_id", null: false
    t.index "project_id, lower(btrim((name)::text))", name: "index_board_columns_on_project_id_and_name", unique: true
    t.index ["id", "project_id"], name: "index_board_columns_on_id_and_project_id", unique: true
    t.index ["project_id"], name: "index_board_columns_on_project_id"
  end

  create_table "board_fields", force: :cascade do |t|
    t.string "key", null: false
    t.string "label", null: false
    t.string "field_type", null: false
    t.jsonb "options", default: [], null: false
    t.text "description"
    t.integer "position", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "project_id", null: false
    t.index ["project_id", "key"], name: "index_board_fields_on_project_id_and_key", unique: true
    t.check_constraint "field_type::text = ANY (ARRAY['text'::character varying, 'number'::character varying, 'date'::character varying, 'enum'::character varying]::text[])", name: "board_fields_field_type"
    t.check_constraint "jsonb_typeof(options) = 'array'::text", name: "board_fields_options_array"
    t.check_constraint "key::text ~ '^[a-z][a-z0-9_]{0,39}$'::text", name: "board_fields_key_format"
  end

  create_table "board_tasks", force: :cascade do |t|
    t.datetime "archived_at"
    t.bigint "assignee_id"
    t.bigint "board_column_id", null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.integer "number", null: false
    t.bigint "parent_task_id"
    t.integer "position", null: false
    t.string "priority"
    t.string "tags", default: [], array: true
    t.string "task_type", default: "not_specified", null: false
    t.string "title", null: false
    t.datetime "updated_at", null: false
    t.bigint "assignee_team_id"
    t.bigint "created_by_id"
    t.jsonb "field_values", default: {}, null: false
    t.bigint "project_id", null: false
    t.index ["assignee_id"], name: "index_board_tasks_on_assignee_id"
    t.index ["assignee_team_id"], name: "index_board_tasks_on_assignee_team_id"
    t.index ["board_column_id"], name: "index_board_tasks_on_board_column_id"
    t.index ["created_by_id"], name: "index_board_tasks_on_created_by_id"
    t.index ["parent_task_id"], name: "index_board_tasks_on_parent_task_id"
    t.index ["project_id", "archived_at"], name: "index_board_tasks_on_project_id_and_archived_at"
    t.index ["project_id", "number"], name: "index_board_tasks_on_project_id_and_number", unique: true
    t.check_constraint "jsonb_typeof(field_values) = 'object'::text", name: "board_tasks_field_values_object"
    t.check_constraint "num_nonnulls(assignee_id, assignee_team_id) <= 1", name: "board_tasks_one_assignee"
    t.check_constraint "number > 0", name: "board_tasks_number_positive"
  end

  create_table "board_view_presets", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.jsonb "filters", default: {}, null: false
    t.string "name", null: false
    t.boolean "shared", default: false, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.bigint "project_id", null: false
    t.index ["project_id", "shared"], name: "index_board_view_presets_on_project_id_and_shared"
    t.index ["project_id", "user_id", "name"], name: "index_board_view_presets_on_project_id_and_user_id_and_name", unique: true
    t.index ["user_id"], name: "index_board_view_presets_on_user_id"
  end

  create_table "board_visits", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "board_id", null: false
    t.datetime "visited_at", null: false
    t.index ["board_id"], name: "index_board_visits_on_board_id"
    t.index ["user_id", "board_id"], name: "index_board_visits_on_user_id_and_board_id", unique: true
  end

  create_table "boards", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "name", null: false
    t.string "preset_origin"
    t.bigint "project_id", null: false
    t.datetime "updated_at", null: false
    t.string "key", null: false
    t.integer "lock_version", default: 0, null: false
    t.index "project_id, lower((name)::text)", name: "index_boards_on_project_id_and_lower_name", unique: true
    t.index ["id", "project_id"], name: "index_boards_on_id_and_project_id", unique: true
    t.index ["project_id", "key"], name: "index_boards_on_project_id_and_key", unique: true
    t.check_constraint "key::text ~ '^[A-Z0-9]{2,5}$'::text AND key::text <> 'MAP'::text", name: "boards_key_format"
  end

  create_table "capacity_meter_reports", force: :cascade do |t|
    t.integer "attempts", default: 0, null: false
    t.jsonb "breakdown", default: {}, null: false
    t.datetime "created_at", null: false
    t.text "error"
    t.string "external_id"
    t.integer "peak_concurrent", default: 0, null: false
    t.datetime "period_start", null: false
    t.string "provider", null: false
    t.integer "quantity_seconds", null: false
    t.datetime "reported_at"
    t.string "state", default: "pending", null: false
    t.integer "unbounded_companies", default: 0, null: false
    t.datetime "updated_at", null: false
    t.jsonb "receipts", default: {}, null: false
    t.index ["provider", "period_start"], name: "index_capacity_meter_reports_on_provider_and_period_start", unique: true
    t.index ["state", "period_start"], name: "index_capacity_meter_reports_on_state_and_period_start"
  end

  create_table "catalog_namespaces", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "display_name", null: false
    t.string "name", null: false
    t.string "owners", default: [], null: false, array: true
    t.datetime "synced_at", null: false
    t.datetime "updated_at", null: false
    t.string "url"
    t.boolean "verified", default: false, null: false
    t.index ["name"], name: "index_catalog_namespaces_on_name", unique: true
  end

  create_table "catalog_search_queries", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "last_searched_at"
    t.integer "search_count", default: 0, null: false
    t.string "term", null: false
    t.datetime "updated_at", null: false
    t.index ["search_count", "last_searched_at"], name: "index_catalog_search_queries_on_demand"
    t.index ["term"], name: "index_catalog_search_queries_on_term", unique: true
  end

  create_table "catalog_skills", force: :cascade do |t|
    t.jsonb "audit", default: {}, null: false
    t.string "audit_risk"
    t.datetime "audited_at"
    t.boolean "bulk_publisher", default: false, null: false
    t.string "content_hash"
    t.datetime "created_at", null: false
    t.text "description"
    t.datetime "description_checked_at"
    t.boolean "featured", default: false, null: false
    t.integer "install_count", default: 0, null: false
    t.integer "installs", default: 0, null: false
    t.string "registry_id", null: false
    t.datetime "registry_synced_at"
    t.virtual "search_vector", type: :tsvector, as: "(((setweight(to_tsvector('simple'::regconfig, (COALESCE(slug, ''::character varying))::text), 'A'::\"char\") || setweight(to_tsvector('simple'::regconfig, (COALESCE(title, ''::character varying))::text), 'A'::\"char\")) || setweight(to_tsvector('simple'::regconfig, (COALESCE(source, ''::character varying))::text), 'B'::\"char\")) || setweight(to_tsvector('simple'::regconfig, COALESCE(description, ''::text)), 'C'::\"char\"))", stored: true
    t.string "slug", null: false
    t.string "source", null: false
    t.string "title"
    t.datetime "updated_at", null: false
    t.index ["audit_risk"], name: "index_catalog_skills_on_audit_risk"
    t.index ["description_checked_at"], name: "index_catalog_skills_on_backfill_queue", where: "(description IS NULL)"
    t.index ["featured", "bulk_publisher", "installs"], name: "index_catalog_skills_on_ranking"
    t.index ["registry_id"], name: "index_catalog_skills_on_registry_id", unique: true
    t.index ["registry_synced_at"], name: "index_catalog_skills_on_registry_synced_at"
    t.index ["search_vector"], name: "index_catalog_skills_on_search_vector", using: :gin
    t.index ["source"], name: "index_catalog_skills_on_source"
  end

  create_table "catalog_templates", force: :cascade do |t|
    t.string "categories", default: [], null: false, array: true
    t.string "commit_sha", null: false
    t.datetime "created_at", null: false
    t.jsonb "definition", default: {}, null: false
    t.jsonb "files", default: {}, null: false
    t.integer "format_version", null: false
    t.integer "install_count", default: 0, null: false
    t.boolean "installable", default: true, null: false
    t.string "kind", null: false
    t.string "name", null: false
    t.string "namespace", null: false
    t.string "package_digest", null: false
    t.text "readme"
    t.text "revocation_reason"
    t.datetime "revoked_at"
    t.text "setup_markdown"
    t.string "slug", null: false
    t.text "summary"
    t.datetime "synced_at", null: false
    t.datetime "updated_at", null: false
    t.integer "version", null: false
    t.bigint "agency_id"
    t.bigint "company_id"
    t.bigint "published_by_id"
    t.bigint "source_project_id"
    t.jsonb "source_selection", default: {}, null: false
    t.index ["agency_id"], name: "index_catalog_templates_on_agency_id"
    t.index ["company_id"], name: "index_catalog_templates_on_company_id"
    t.index ["kind"], name: "index_catalog_templates_on_kind"
    t.index ["namespace", "slug"], name: "index_catalog_templates_on_namespace_and_slug", unique: true
    t.index ["published_by_id"], name: "index_catalog_templates_on_published_by_id"
    t.index ["source_project_id"], name: "index_catalog_templates_on_source_project_id"
    t.check_constraint "agency_id IS NULL OR company_id IS NULL", name: "catalog_templates_one_owner"
  end

  create_table "chat_channel_connections", force: :cascade do |t|
    t.bigint "chat_conversation_id", null: false
    t.bigint "company_id", null: false
    t.bigint "requested_by_id"
    t.string "posted_by_external_id"
    t.string "posted_by_name"
    t.string "confirmation_message_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "confirmation_url"
    t.bigint "project_id"
    t.index ["chat_conversation_id", "company_id", "project_id"], name: "idx_chat_channel_connections_conversation_company_project", unique: true, nulls_not_distinct: true
    t.index ["company_id"], name: "index_chat_channel_connections_on_company_id"
    t.index ["project_id"], name: "index_chat_channel_connections_on_project_id"
    t.index ["requested_by_id"], name: "index_chat_channel_connections_on_requested_by_id"
  end

  create_table "chat_connect_codes", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "project_id", null: false
    t.bigint "trigger_binding_id"
    t.bigint "requested_by_id"
    t.bigint "chat_channel_connection_id"
    t.string "provider", null: false
    t.string "code_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "redeemed_at"
    t.string "failure_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "channel_name"
    t.string "team_name"
    t.bigint "integration_id"
    t.index ["chat_channel_connection_id"], name: "index_chat_connect_codes_on_chat_channel_connection_id"
    t.index ["code_digest"], name: "index_chat_connect_codes_on_code_digest", unique: true
    t.index ["company_id"], name: "index_chat_connect_codes_on_company_id"
    t.index ["integration_id"], name: "index_chat_connect_codes_on_integration_id"
    t.index ["project_id"], name: "index_chat_connect_codes_on_project_id"
    t.index ["requested_by_id"], name: "index_chat_connect_codes_on_requested_by_id"
    t.index ["trigger_binding_id"], name: "index_chat_connect_codes_on_trigger_binding_id"
  end

  create_table "chat_conversations", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "external_id", null: false
    t.boolean "installed", default: true, null: false
    t.bigint "integration_id"
    t.string "kind", null: false
    t.datetime "last_activity_at"
    t.string "name"
    t.string "provider", null: false
    t.string "service_url"
    t.string "team_aad_group_id"
    t.string "team_external_id"
    t.string "team_name"
    t.string "tenant_id"
    t.datetime "updated_at", null: false
    t.datetime "welcomed_at"
    t.bigint "chat_workspace_id"
    t.index ["chat_workspace_id", "external_id"], name: "index_chat_conversations_on_chat_workspace_id_and_external_id", unique: true
    t.index ["chat_workspace_id"], name: "index_chat_conversations_on_chat_workspace_id"
    t.index ["integration_id", "external_id"], name: "index_chat_conversations_on_integration_id_and_external_id", unique: true
    t.index ["integration_id"], name: "index_chat_conversations_on_integration_id"
  end

  create_table "chat_identities", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "external_user_id", null: false
    t.datetime "linked_at", null: false
    t.string "proof", null: false
    t.string "provider", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.string "workspace_id", null: false
    t.index ["provider", "workspace_id", "external_user_id"], name: "index_chat_identities_on_sender", unique: true
    t.index ["user_id"], name: "index_chat_identities_on_user_id"
  end

  create_table "chat_messages", force: :cascade do |t|
    t.bigint "chat_conversation_id", null: false
    t.bigint "company_id", null: false
    t.string "message_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "project_id"
    t.bigint "workflow_run_id"
    t.jsonb "decisions", default: {}, null: false
    t.index ["chat_conversation_id", "message_id"], name: "index_chat_messages_on_chat_conversation_id_and_message_id", unique: true
    t.index ["company_id"], name: "index_chat_messages_on_company_id"
    t.index ["project_id"], name: "index_chat_messages_on_project_id"
  end

  create_table "chat_workspaces", force: :cascade do |t|
    t.string "provider", null: false
    t.string "external_id", null: false
    t.string "name"
    t.string "status", default: "active", null: false
    t.jsonb "settings", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["provider", "external_id"], name: "index_chat_workspaces_on_provider_and_external_id", unique: true
  end

  create_table "column_transitions", force: :cascade do |t|
    t.bigint "actor_id"
    t.string "actor_type", null: false
    t.bigint "board_task_id", null: false
    t.datetime "created_at", null: false
    t.bigint "from_column_id"
    t.bigint "to_column_id"
    t.bigint "workflow_run_id"
    t.index ["actor_id"], name: "index_column_transitions_on_actor_id"
    t.index ["board_task_id"], name: "index_column_transitions_on_board_task_id"
    t.index ["from_column_id"], name: "index_column_transitions_on_from_column_id"
    t.index ["to_column_id", "created_at"], name: "index_column_transitions_on_to_column_id_and_created_at"
    t.index ["workflow_run_id"], name: "index_column_transitions_on_workflow_run_id"
  end

  create_table "column_workflow_bindings", force: :cascade do |t|
    t.bigint "board_column_id", null: false
    t.integer "cooldown_seconds", default: 5, null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.string "trigger_mode", default: "manual", null: false
    t.datetime "updated_at", null: false
    t.bigint "workflow_id", null: false
    t.index ["board_column_id"], name: "index_column_workflow_bindings_on_board_column_id", unique: true
    t.index ["created_by_id"], name: "index_column_workflow_bindings_on_created_by_id"
    t.index ["workflow_id"], name: "index_column_workflow_bindings_on_workflow_id"
  end

  create_table "companies", force: :cascade do |t|
    t.boolean "auto_accept_users", default: false, null: false
    t.string "billing_state", default: "active", null: false
    t.datetime "created_at", null: false
    t.string "display_name"
    t.string "domain_verification_token"
    t.datetime "domain_verified_at"
    t.string "email_domain", null: false
    t.text "logo_data"
    t.string "logo_url"
    t.string "name", null: false
    t.string "primary_color", default: "#4785FF"
    t.string "secondary_color", default: "#bb9af7"
    t.jsonb "settings", default: {}, null: false
    t.string "slug", null: false
    t.string "state", null: false
    t.string "stripe_customer_id"
    t.string "stripe_subscription_id"
    t.datetime "updated_at", null: false
    t.datetime "billing_period_starts_at"
    t.datetime "billing_period_ends_at"
    t.datetime "billing_cancels_at"
    t.string "billing_block_reason"
    t.string "billing_unpaid_invoice_url"
    t.datetime "billing_event_at"
    t.boolean "managed_by_aixle", default: false, null: false
    t.datetime "trial_started_at"
    t.string "billing_provider", default: "none", null: false
    t.datetime "billing_provider_since"
    t.integer "trial_hours"
    t.uuid "public_id", default: -> { "gen_random_uuid()" }, null: false
    t.bigint "created_by_id"
    t.boolean "analytics_enabled", default: true, null: false
    t.string "account_segment", default: "customer", null: false
    t.datetime "first_paid_at"
    t.datetime "deletion_due_at"
    t.datetime "deletion_restored_at"
    t.index ["billing_provider"], name: "index_companies_on_billing_provider"
    t.index ["billing_state"], name: "index_companies_on_billing_state"
    t.index ["created_by_id"], name: "index_companies_on_created_by_id"
    t.index ["email_domain"], name: "index_companies_on_email_domain", unique: true
    t.index ["name"], name: "index_companies_on_name", unique: true
    t.index ["public_id"], name: "index_companies_on_public_id", unique: true
    t.index ["slug"], name: "index_companies_on_slug", unique: true
    t.index ["state"], name: "index_companies_on_state"
    t.index ["stripe_customer_id"], name: "index_companies_on_stripe_customer_id", unique: true, where: "(stripe_customer_id IS NOT NULL)"
  end

  create_table "company_auth_policies", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.bigint "identity_provider_id", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "identity_provider_id"], name: "index_company_auth_policies_unique_pair", unique: true
    t.index ["company_id"], name: "index_company_auth_policies_on_company_id"
    t.index ["identity_provider_id"], name: "index_company_auth_policies_on_identity_provider_id"
  end

  create_table "company_billing_state_changes", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.string "billing_state", null: false
    t.datetime "occurred_at", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "occurred_at"], name: "index_billing_state_changes_on_company_and_time"
    t.index ["company_id"], name: "index_company_billing_state_changes_on_company_id"
    t.index ["occurred_at"], name: "index_company_billing_state_changes_on_occurred_at"
  end

  create_table "company_capacity_changes", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.integer "max_sessions"
    t.datetime "occurred_at", null: false
    t.index ["company_id", "occurred_at"], name: "index_company_capacity_changes_on_company_id_and_occurred_at"
    t.index ["company_id"], name: "index_company_capacity_changes_on_company_id"
    t.index ["occurred_at"], name: "index_company_capacity_changes_on_occurred_at"
  end

  create_table "company_capacity_usages", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "period_start", null: false
    t.integer "quantity_seconds", default: 0, null: false
    t.index ["company_id", "period_start"], name: "index_company_capacity_usages_on_company_id_and_period_start", unique: true
    t.index ["company_id"], name: "index_company_capacity_usages_on_company_id"
    t.index ["period_start"], name: "index_company_capacity_usages_on_period_start"
  end

  create_table "company_memberships", force: :cascade do |t|
    t.datetime "accepted_at"
    t.datetime "agent_setup_skipped_at"
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "invited_at"
    t.bigint "invited_by_id"
    t.datetime "onboarding_completed_at"
    t.string "onboarding_state", default: "step1", null: false
    t.string "position"
    t.string "preferred_agent_language", default: "en"
    t.datetime "product_tour_a_finished_at"
    t.datetime "product_tour_b_finished_at"
    t.datetime "reminded_at"
    t.string "role", default: "employee", null: false
    t.text "selected_agents", default: [], array: true
    t.string "state", default: "invited", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.string "runtime_order", default: [], null: false, array: true
    t.bigint "agency_id"
    t.datetime "pinned_at"
    t.datetime "last_opened_at"
    t.index ["agency_id"], name: "index_company_memberships_on_agency_id"
    t.index ["company_id"], name: "index_company_memberships_on_company_id"
    t.index ["invited_by_id"], name: "index_company_memberships_on_invited_by_id"
    t.index ["onboarding_state"], name: "index_company_memberships_on_onboarding_state"
    t.index ["state"], name: "index_company_memberships_on_state"
    t.index ["user_id", "company_id"], name: "index_company_memberships_on_user_id_and_company_id", unique: true
  end

  create_table "company_usage_hours", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.datetime "period_start", null: false
    t.integer "limit_min"
    t.integer "limit_max"
    t.integer "unlimited_seconds", default: 0, null: false
    t.integer "offered_seconds", default: 0, null: false
    t.string "billing_class", null: false
    t.integer "occupied_seconds", default: 0, null: false
    t.integer "peak_workers", default: 0, null: false
    t.integer "sessions_queued", default: 0, null: false
    t.integer "sessions_admitted", default: 0, null: false
    t.integer "wait_seconds_total", default: 0, null: false
    t.integer "wait_seconds_max", default: 0, null: false
    t.integer "sessions_succeeded", default: 0, null: false
    t.integer "sessions_failed", default: 0, null: false
    t.datetime "computed_at", null: false
    t.index ["company_id", "period_start"], name: "index_company_usage_hours_on_company_id_and_period_start", unique: true
    t.index ["period_start"], name: "index_company_usage_hours_on_period_start"
  end

  create_table "config_item_accesses", force: :cascade do |t|
    t.string "channel", default: "get_config_item", null: false
    t.bigint "config_item_id", null: false
    t.string "config_item_name", null: false
    t.datetime "created_at", null: false
    t.string "item_type", null: false
    t.bigint "terminal_session_id", null: false
    t.bigint "user_id"
    t.index ["config_item_id"], name: "index_config_item_accesses_on_config_item_id"
    t.index ["created_at"], name: "index_config_item_accesses_on_created_at"
    t.index ["terminal_session_id"], name: "index_config_item_accesses_on_terminal_session_id"
  end

  create_table "config_items", force: :cascade do |t|
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.text "description"
    t.text "encrypted_value"
    t.string "item_type", null: false
    t.string "name", null: false
    t.bigint "project_id"
    t.bigint "scope_id", null: false
    t.string "scope_type", null: false
    t.datetime "updated_at", null: false
    t.text "value"
    t.index ["company_id"], name: "index_config_items_on_company_id"
    t.index ["project_id"], name: "index_config_items_on_project_id"
    t.index ["scope_type", "scope_id", "name"], name: "index_config_items_on_scope_type_and_scope_id_and_name", unique: true
    t.index ["scope_type", "scope_id"], name: "index_config_items_on_scope_type_and_scope_id"
  end

  add_check_constraint "config_items", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL", name: "config_items_tenant_columns", validate: false

  create_table "connectors", force: :cascade do |t|
    t.boolean "bulk_publisher", default: false, null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.boolean "featured", default: false, null: false
    t.integer "install_count", default: 0, null: false
    t.boolean "is_latest", default: true, null: false
    t.jsonb "manifest", default: {}, null: false
    t.string "name", null: false
    t.string "normalizer_version"
    t.datetime "registry_updated_at"
    t.string "repository_url"
    t.virtual "search_vector", type: :tsvector, as: "((setweight(to_tsvector('simple'::regconfig, (COALESCE(name, ''::character varying))::text), 'A'::\"char\") || setweight(to_tsvector('simple'::regconfig, (COALESCE(title, ''::character varying))::text), 'A'::\"char\")) || setweight(to_tsvector('simple'::regconfig, COALESCE(description, ''::text)), 'B'::\"char\"))", stored: true
    t.string "status", default: "active", null: false
    t.string "title"
    t.datetime "updated_at", null: false
    t.string "version"
    t.index ["bulk_publisher"], name: "index_connectors_on_bulk_publisher"
    t.index ["install_count", "featured", "registry_updated_at"], name: "index_connectors_on_ranking"
    t.index ["name"], name: "index_connectors_on_name", unique: true
    t.index ["normalizer_version"], name: "index_connectors_on_normalizer_version"
    t.index ["registry_updated_at"], name: "index_connectors_on_registry_updated_at"
    t.index ["search_vector"], name: "index_connectors_on_search_vector", using: :gin
    t.index ["status"], name: "index_connectors_on_status"
  end

  create_table "email_inboxes", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.string "local_part", null: false
    t.string "sender_policy", default: "anyone", null: false
    t.jsonb "allowed_senders", default: [], null: false
    t.string "sender_name"
    t.datetime "replies_paused_at"
    t.string "replies_paused_reason"
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_email_inboxes_on_created_by_id"
    t.index ["local_part"], name: "index_email_inboxes_on_local_part", unique: true
    t.index ["project_id"], name: "index_email_inboxes_on_project_id"
  end

  create_table "email_messages", force: :cascade do |t|
    t.bigint "email_inbox_id", null: false
    t.string "direction", null: false
    t.string "message_id", null: false
    t.string "thread_key"
    t.string "in_reply_to"
    t.string "from_address"
    t.string "from_name"
    t.jsonb "to_addresses", default: [], null: false
    t.jsonb "cc_addresses", default: [], null: false
    t.string "subject"
    t.text "text"
    t.boolean "authenticated", default: false, null: false
    t.jsonb "verdicts", default: {}, null: false
    t.string "status", null: false
    t.string "drop_reason"
    t.jsonb "raw_location", default: {}, null: false
    t.jsonb "attachments", default: [], null: false
    t.jsonb "asset_ids", default: [], null: false
    t.string "ses_message_id"
    t.bigint "trigger_event_id"
    t.bigint "board_task_id"
    t.bigint "workflow_run_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "delivery_report", default: {}, null: false
    t.index ["board_task_id"], name: "index_email_messages_on_board_task_id"
    t.index ["created_at"], name: "index_email_messages_on_created_at"
    t.index ["email_inbox_id", "created_at"], name: "index_email_messages_on_email_inbox_id_and_created_at"
    t.index ["email_inbox_id", "message_id"], name: "index_email_messages_on_email_inbox_id_and_message_id", unique: true
    t.index ["email_inbox_id", "thread_key"], name: "index_email_messages_on_email_inbox_id_and_thread_key"
    t.index ["ses_message_id"], name: "index_email_messages_on_ses_message_id", where: "(ses_message_id IS NOT NULL)"
    t.index ["trigger_event_id"], name: "index_email_messages_on_trigger_event_id"
    t.index ["workflow_run_id"], name: "index_email_messages_on_workflow_run_id"
  end

  create_table "entity_versions", force: :cascade do |t|
    t.bigint "author_id"
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.string "event", null: false
    t.jsonb "metadata", default: {}, null: false
    t.integer "number", null: false
    t.bigint "project_id"
    t.bigint "restored_from_id"
    t.jsonb "snapshot", default: {}, null: false
    t.integer "snapshot_format", default: 1, null: false
    t.string "source", null: false
    t.bigint "terminal_session_id"
    t.bigint "versionable_id", null: false
    t.string "versionable_type", null: false
    t.index ["project_id", "created_at"], name: "index_entity_versions_on_project_id_and_created_at"
    t.index ["terminal_session_id"], name: "index_entity_versions_on_terminal_session_id", where: "(terminal_session_id IS NOT NULL)"
    t.index ["versionable_type", "versionable_id", "number"], name: "index_entity_versions_on_versionable_and_number", unique: true
    t.check_constraint "number > 0", name: "entity_versions_number_positive"
  end

  create_table "external_resources", force: :cascade do |t|
    t.bigint "board_task_id", null: false
    t.datetime "created_at", null: false
    t.jsonb "data", default: {}, null: false
    t.string "external_id", null: false
    t.string "instance", null: false
    t.string "kind", null: false
    t.string "provider", null: false
    t.datetime "updated_at", null: false
    t.index ["board_task_id", "kind", "provider", "instance", "external_id"], name: "idx_external_resources_unique", unique: true
    t.index ["kind", "provider", "instance", "external_id"], name: "idx_external_resources_identity"
  end

  create_table "feature_flag_overrides", force: :cascade do |t|
    t.bigint "feature_flag_id", null: false
    t.bigint "company_id", null: false
    t.boolean "enabled", null: false
    t.text "reason", null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_feature_flag_overrides_on_company_id"
    t.index ["created_by_id"], name: "index_feature_flag_overrides_on_created_by_id"
    t.index ["feature_flag_id", "company_id"], name: "index_feature_flag_overrides_on_feature_flag_id_and_company_id", unique: true
  end

  create_table "feature_flag_project_overrides", force: :cascade do |t|
    t.bigint "feature_flag_id", null: false
    t.bigint "project_id", null: false
    t.boolean "enabled", null: false
    t.text "reason", null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_feature_flag_project_overrides_on_created_by_id"
    t.index ["feature_flag_id", "project_id"], name: "idx_ff_project_overrides_flag_project", unique: true
    t.index ["project_id"], name: "index_feature_flag_project_overrides_on_project_id"
  end

  create_table "feature_flags", force: :cascade do |t|
    t.string "key", null: false
    t.boolean "enabled"
    t.integer "rollout_percent"
    t.bigint "updated_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_feature_flags_on_key", unique: true
    t.index ["updated_by_id"], name: "index_feature_flags_on_updated_by_id"
  end

  create_table "feedback_attachments", force: :cascade do |t|
    t.bigint "feedback_submission_id", null: false
    t.string "name", null: false
    t.jsonb "file_data"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["feedback_submission_id"], name: "index_feedback_attachments_on_feedback_submission_id"
  end

  create_table "feedback_submissions", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "user_id"
    t.string "kind", null: false
    t.text "message", null: false
    t.string "page_url"
    t.string "app_version"
    t.datetime "slack_delivered_at"
    t.datetime "board_delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_feedback_submissions_on_company_id"
    t.index ["user_id", "created_at"], name: "index_feedback_submissions_on_user_id_and_created_at"
  end

  create_table "folders", force: :cascade do |t|
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.string "path", null: false
    t.bigint "project_id"
    t.bigint "scope_id", null: false
    t.string "scope_type", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_folders_on_company_id"
    t.index ["created_by_id"], name: "index_folders_on_created_by_id"
    t.index ["project_id"], name: "index_folders_on_project_id"
    t.index ["scope_type", "scope_id", "path"], name: "index_folders_on_scope_and_path", unique: true
    t.index ["scope_type", "scope_id"], name: "index_folders_on_scope_type_and_scope_id"
  end

  add_check_constraint "folders", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL OR scope_type::text = 'Company'::text AND project_id IS NULL AND company_id = scope_id", name: "folders_tenant_columns", validate: false

  create_table "gates", force: :cascade do |t|
    t.bigint "board_task_id", null: false
    t.datetime "created_at", null: false
    t.bigint "creator_id"
    t.string "diagnostic_reason"
    t.datetime "expires_at", null: false
    t.string "gate_type", null: false
    t.datetime "last_reconciled_at"
    t.jsonb "metadata", default: {}, null: false
    t.integer "reconcile_attempts", default: 0, null: false
    t.jsonb "reconciliation_log", default: [], null: false
    t.jsonb "resolution_data", default: {}, null: false
    t.datetime "resolved_at"
    t.string "status", default: "pending", null: false
    t.datetime "updated_at", null: false
    t.bigint "on_pass_column_id"
    t.bigint "on_fail_column_id"
    t.datetime "settled_at"
    t.index "(((metadata ->> 'pipeline_id'::text))::bigint)", name: "index_gates_on_metadata_pipeline_id", where: "((gate_type)::text = 'gitlab_pipeline_completed'::text)"
    t.index "(((metadata ->> 'pr_number'::text))::integer)", name: "index_gates_on_metadata_pr_number"
    t.index "(((metadata ->> 'run_id'::text))::bigint)", name: "index_gates_on_metadata_run_id"
    t.index "((metadata ->> 'repo_full_name'::text))", name: "index_gates_on_metadata_repo_full_name"
    t.index ["board_task_id"], name: "index_gates_on_board_task_id"
    t.index ["creator_id"], name: "index_gates_on_creator_id"
    t.index ["gate_type", "status"], name: "index_gates_on_gate_type_and_status"
    t.index ["on_fail_column_id"], name: "index_gates_on_on_fail_column_id"
    t.index ["on_pass_column_id"], name: "index_gates_on_on_pass_column_id"
    t.index ["status", "expires_at"], name: "index_gates_on_status_and_expires_at", where: "((status)::text <> 'resolved'::text)"
    t.index ["status"], name: "index_gates_on_status"
  end

  create_table "google_credential_issuances", force: :cascade do |t|
    t.bigint "google_role_id"
    t.bigint "project_id", null: false
    t.bigint "terminal_session_id"
    t.bigint "step_run_id"
    t.bigint "user_id"
    t.string "role_name", null: false
    t.string "kind", null: false
    t.string "account_email", null: false
    t.string "scopes", default: [], null: false, array: true
    t.string "subject"
    t.string "jti"
    t.text "encrypted_access_token", null: false
    t.datetime "expires_at", null: false
    t.datetime "created_at", null: false
    t.index ["google_role_id"], name: "index_google_credential_issuances_on_google_role_id"
    t.index ["project_id", "created_at"], name: "index_google_issuances_on_project_and_created_at"
    t.index ["project_id"], name: "index_google_credential_issuances_on_project_id"
    t.index ["step_run_id"], name: "index_google_credential_issuances_on_step_run_id"
    t.index ["terminal_session_id"], name: "index_google_credential_issuances_on_terminal_session_id"
    t.index ["user_id"], name: "index_google_credential_issuances_on_user_id"
  end

  create_table "google_roles", force: :cascade do |t|
    t.bigint "integration_id", null: false
    t.string "name", null: false
    t.string "kind", default: "service_account", null: false
    t.string "scopes", default: [], null: false, array: true
    t.string "workload_identity_provider"
    t.string "service_account_email"
    t.integer "token_lifetime_seconds", default: 3600, null: false
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_google_roles_on_created_by_id"
    t.index ["integration_id", "name"], name: "index_google_roles_on_integration_id_and_name", unique: true
    t.index ["integration_id"], name: "index_google_roles_on_integration_id"
    t.check_constraint "cardinality(scopes) > 0", name: "google_roles_scopes_present"
    t.check_constraint "kind::text = 'service_account'::text", name: "google_roles_kind"
    t.check_constraint "token_lifetime_seconds >= 900 AND token_lifetime_seconds <= 3600", name: "google_roles_token_lifetime"
  end

  create_table "identity_providers", force: :cascade do |t|
    t.bigint "company_id"
    t.jsonb "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.text "encrypted_secret"
    t.string "kind", null: false
    t.string "name"
    t.string "scope", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id", "kind", "name"], name: "index_identity_providers_unique_company_connection", unique: true, where: "((scope)::text = 'company'::text)"
    t.index ["company_id"], name: "index_identity_providers_on_company_id"
    t.index ["kind"], name: "index_identity_providers_unique_deployment_kind", unique: true, where: "((scope)::text = 'deployment'::text)"
    t.check_constraint "scope::text = 'deployment'::text AND company_id IS NULL OR scope::text = 'company'::text AND company_id IS NOT NULL", name: "identity_providers_scope_company_consistency"
  end

  create_table "insights_otlp_batches", force: :cascade do |t|
    t.integer "attempts", default: 0, null: false
    t.datetime "claimed_until"
    t.datetime "created_at", null: false
    t.bigint "integration_id", null: false
    t.string "last_error"
    t.datetime "next_attempt_at"
    t.binary "payload", null: false
    t.bigint "project_id", null: false
    t.integer "record_count", null: false
    t.string "signal", null: false
    t.string "state", default: "pending", null: false
    t.bigint "terminal_session_id", null: false
    t.datetime "updated_at", null: false
    t.index ["integration_id", "state", "next_attempt_at"], name: "index_insights_otlp_batches_due"
    t.index ["project_id", "state"], name: "index_insights_otlp_batches_on_project_id_and_state"
    t.index ["terminal_session_id"], name: "index_insights_otlp_batches_on_terminal_session_id"
  end

  create_table "integration_data", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at"
    t.bigint "integration_id", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.jsonb "value", default: {}, null: false
    t.index "((value ->> 'workspace_id'::text))", name: "index_integration_data_on_coder_workspace_lock", unique: true, where: "((key)::text ~~ 'coder:workspace_lock:%'::text)"
    t.index ["expires_at"], name: "ix_integration_data_expires_at", where: "(expires_at IS NOT NULL)"
    t.index ["integration_id", "key"], name: "ix_integration_data_integration_key", unique: true
    t.index ["integration_id"], name: "index_integration_data_on_integration_id"
  end

  create_table "integrations", force: :cascade do |t|
    t.bigint "azure_devops_installation_id"
    t.bigint "company_id", null: false
    t.bigint "connected_by_id"
    t.datetime "created_at", null: false
    t.text "credentials"
    t.bigint "github_installation_id"
    t.string "name", null: false
    t.bigint "project_id"
    t.string "provider", null: false
    t.jsonb "settings", default: {}
    t.string "status", default: "inactive", null: false
    t.datetime "updated_at", null: false
    t.bigint "bitbucket_installation_id"
    t.bigint "chat_workspace_id"
    t.index ["azure_devops_installation_id"], name: "index_integrations_on_azure_devops_installation_id"
    t.index ["bitbucket_installation_id"], name: "index_integrations_on_bitbucket_installation_id"
    t.index ["chat_workspace_id"], name: "index_integrations_on_chat_workspace_id"
    t.index ["company_id", "provider"], name: "index_integrations_on_company_id_and_provider"
    t.index ["company_id"], name: "index_integrations_on_company_id"
    t.index ["company_id"], name: "index_integrations_one_google_workspace_per_company", unique: true, where: "(((provider)::text = 'google_workspace'::text) AND (project_id IS NULL))"
    t.index ["github_installation_id"], name: "index_integrations_on_github_installation_id"
    t.index ["id", "company_id"], name: "index_integrations_on_id_and_company_id", unique: true
    t.index ["project_id", "provider"], name: "index_integrations_on_project_id_and_provider", where: "(project_id IS NOT NULL)"
    t.index ["project_id"], name: "index_integrations_on_project_id"
    t.index ["status"], name: "index_integrations_on_status"
  end

  create_table "legal_acceptances", force: :cascade do |t|
    t.bigint "user_id"
    t.bigint "company_id"
    t.string "document", null: false
    t.string "version", null: false
    t.datetime "accepted_at", null: false
    t.string "ip_address"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "user_email"
    t.string "company_name"
    t.string "company_email_domain"
    t.index ["company_id", "document", "version"], name: "index_legal_acceptances_on_company_id_and_document_and_version"
    t.index ["user_id", "document", "version"], name: "index_legal_acceptances_on_user_id_and_document_and_version"
  end

  create_table "magic_link_tokens", force: :cascade do |t|
    t.datetime "consumed_at"
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "requested_ip"
    t.string "token_digest", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["expires_at"], name: "index_magic_link_tokens_on_expires_at"
    t.index ["token_digest"], name: "index_magic_link_tokens_on_token_digest", unique: true
    t.index ["user_id"], name: "index_magic_link_tokens_on_user_id"
  end

  create_table "marketplace_licenses", force: :cascade do |t|
    t.string "license_arn", null: false
    t.string "customer_aws_account_id", null: false
    t.string "product_code", null: false
    t.string "agreement_id"
    t.string "customer_identifier"
    t.bigint "company_id"
    t.string "subscription_state", default: "pending", null: false
    t.string "offer_identifier"
    t.string "registered_offer_type"
    t.datetime "subscribed_at"
    t.datetime "ended_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "proposed_company_id"
    t.string "proposed_by_email"
    t.datetime "proposed_at"
    t.datetime "proposal_decided_at"
    t.string "proposal_state"
    t.string "previous_agreement_id"
    t.decimal "price_per_minute", precision: 12, scale: 8
    t.string "price_currency"
    t.index ["agreement_id"], name: "index_marketplace_licenses_on_agreement_id"
    t.index ["company_id"], name: "index_marketplace_licenses_on_company_id", unique: true, where: "((company_id IS NOT NULL) AND ((subscription_state)::text <> 'ended'::text))"
    t.index ["customer_aws_account_id"], name: "index_marketplace_licenses_on_customer_aws_account_id"
    t.index ["license_arn"], name: "index_marketplace_licenses_on_license_arn", unique: true
    t.index ["proposed_company_id"], name: "index_marketplace_licenses_on_proposed_company_id"
    t.index ["subscription_state"], name: "index_marketplace_licenses_on_subscription_state"
  end

  create_table "marketplace_subscription_events", force: :cascade do |t|
    t.string "event_id", null: false
    t.string "detail_type", null: false
    t.string "agreement_id"
    t.string "license_arn"
    t.bigint "marketplace_license_id"
    t.datetime "occurred_at", null: false
    t.datetime "applied_at"
    t.jsonb "detail", default: {}, null: false
    t.string "failure"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "metered"
    t.jsonb "metered_receipts", default: {}, null: false
    t.index ["agreement_id"], name: "index_marketplace_subscription_events_on_agreement_id"
    t.index ["applied_at", "occurred_at"], name: "idx_on_applied_at_occurred_at_9b9f6d64f1"
    t.index ["event_id"], name: "index_marketplace_subscription_events_on_event_id", unique: true
    t.index ["marketplace_license_id"], name: "idx_on_marketplace_license_id_bbeb7c9440"
  end

  create_table "mcp_auth_clients", force: :cascade do |t|
    t.string "client_id", null: false
    t.string "client_name"
    t.string "redirect_uris", default: [], null: false, array: true
    t.datetime "last_used_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["client_id"], name: "index_mcp_auth_clients_on_client_id", unique: true
  end

  create_table "mcp_auth_grants", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "client_id", null: false
    t.string "client_kind", null: false
    t.string "client_name", null: false
    t.string "redirect_uri", null: false
    t.string "resource"
    t.string "scope"
    t.bigint "proof_provider_ids", default: [], null: false, array: true
    t.string "code_digest"
    t.string "code_challenge"
    t.datetime "code_expires_at"
    t.datetime "code_used_at"
    t.datetime "expires_at"
    t.datetime "last_used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code_digest"], name: "index_mcp_auth_grants_on_code_digest", unique: true
    t.index ["user_id", "revoked_at"], name: "index_mcp_auth_grants_on_user_id_and_revoked_at"
  end

  create_table "mcp_auth_tokens", force: :cascade do |t|
    t.bigint "grant_id", null: false
    t.string "kind", null: false
    t.string "token_digest", null: false
    t.datetime "expires_at", null: false
    t.datetime "rotated_at"
    t.datetime "created_at", null: false
    t.index ["grant_id"], name: "index_mcp_auth_tokens_on_grant_id"
    t.index ["token_digest"], name: "index_mcp_auth_tokens_on_token_digest", unique: true
  end

  create_table "mcp_servers", force: :cascade do |t|
    t.datetime "archived_at"
    t.jsonb "args", default: []
    t.string "auth_type", default: "none", null: false
    t.string "command"
    t.bigint "company_id"
    t.jsonb "connector_manifest", default: {}, null: false
    t.string "connector_name"
    t.string "connector_version"
    t.datetime "created_at", null: false
    t.string "credential_scope", default: "shared", null: false
    t.integer "current_version_number", default: 0, null: false
    t.text "description"
    t.boolean "enabled", default: true, null: false
    t.text "encrypted_env"
    t.text "encrypted_headers"
    t.jsonb "env", default: {}
    t.jsonb "headers", default: {}
    t.string "kind", default: "custom", null: false
    t.string "name", null: false
    t.bigint "project_id"
    t.bigint "scope_id"
    t.string "scope_type"
    t.jsonb "tool_drift", default: {}, null: false
    t.jsonb "tool_snapshot", default: {}, null: false
    t.datetime "tool_snapshot_at"
    t.string "transport", default: "sse"
    t.datetime "updated_at", null: false
    t.string "url"
    t.jsonb "tool_catalog", default: [], null: false
    t.datetime "tool_catalog_at"
    t.index ["company_id"], name: "index_mcp_servers_on_company_id"
    t.index ["connector_name"], name: "index_mcp_servers_on_connector_name"
    t.index ["id"], name: "index_mcp_servers_with_tool_drift", where: "(tool_drift <> '{}'::jsonb)"
    t.index ["name", "scope_type", "scope_id"], name: "index_mcp_servers_on_name_and_scope_type_and_scope_id", unique: true, where: "(archived_at IS NULL)", nulls_not_distinct: true
    t.index ["project_id"], name: "index_mcp_servers_on_project_id"
    t.index ["scope_type", "scope_id"], name: "index_mcp_servers_on_scope"
  end

  add_check_constraint "mcp_servers", "project_id IS NULL AND company_id IS NULL OR scope_type IS NULL AND scope_id IS NULL AND project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL", name: "mcp_servers_tenant_columns", validate: false

  create_table "notification_company_mutes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_notification_company_mutes_on_company_id"
    t.index ["user_id", "company_id"], name: "index_notification_company_mutes_on_user_id_and_company_id", unique: true
    t.index ["user_id"], name: "index_notification_company_mutes_on_user_id"
  end

  create_table "notification_preferences", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.string "kind", null: false
    t.boolean "enabled", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["user_id", "kind"], name: "index_notification_preferences_on_user_id_and_kind", unique: true
  end

  create_table "notification_project_mutes", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "project_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["project_id"], name: "index_notification_project_mutes_on_project_id"
    t.index ["user_id", "project_id"], name: "index_notification_project_mutes_on_user_id_and_project_id", unique: true
  end

  create_table "notifications", force: :cascade do |t|
    t.bigint "user_id", null: false
    t.bigint "company_id"
    t.bigint "project_id"
    t.string "kind", null: false
    t.string "subject_type"
    t.bigint "subject_id"
    t.bigint "actor_id"
    t.jsonb "params", default: {}, null: false
    t.string "group_key"
    t.integer "count", default: 1, null: false
    t.datetime "last_occurred_at", null: false
    t.datetime "read_at"
    t.datetime "archived_at"
    t.datetime "resolved_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_notifications_on_company_id"
    t.index ["project_id"], name: "index_notifications_on_project_id"
    t.index ["subject_type", "subject_id"], name: "index_notifications_on_subject"
    t.index ["user_id", "group_key"], name: "index_notifications_open_group", unique: true, where: "((group_key IS NOT NULL) AND (read_at IS NULL) AND (archived_at IS NULL))"
    t.index ["user_id", "last_occurred_at"], name: "index_notifications_inbox", order: { last_occurred_at: :desc }, where: "(archived_at IS NULL)"
    t.index ["user_id"], name: "index_notifications_unread", where: "((read_at IS NULL) AND (archived_at IS NULL))"
    t.check_constraint "count > 0", name: "notifications_count_positive"
  end

  create_table "oauth_clients", force: :cascade do |t|
    t.string "authorization_endpoint"
    t.string "client_id", null: false
    t.datetime "created_at", null: false
    t.text "encrypted_client_secret"
    t.string "issuer"
    t.bigint "mcp_server_id"
    t.jsonb "metadata", default: {}, null: false
    t.string "registration_endpoint"
    t.string "scopes"
    t.string "source", null: false
    t.string "token_endpoint"
    t.datetime "updated_at", null: false
    t.bigint "integration_id"
    t.index ["integration_id"], name: "index_oauth_clients_on_integration_id", unique: true, where: "(integration_id IS NOT NULL)"
    t.index ["issuer", "client_id"], name: "index_oauth_clients_on_issuer_and_client_id", unique: true, where: "((mcp_server_id IS NULL) AND (integration_id IS NULL))"
    t.index ["mcp_server_id"], name: "index_oauth_clients_on_mcp_server_id", unique: true, where: "(mcp_server_id IS NOT NULL)"
    t.index ["source"], name: "index_oauth_clients_on_source"
    t.check_constraint "mcp_server_id IS NULL OR integration_id IS NULL", name: "oauth_clients_one_owner"
  end

  create_table "oauth_credentials", force: :cascade do |t|
    t.bigint "connected_by_id"
    t.datetime "created_at", null: false
    t.text "encrypted_access_token"
    t.text "encrypted_refresh_token"
    t.datetime "expires_at"
    t.datetime "last_refreshed_at"
    t.bigint "mcp_server_id"
    t.jsonb "metadata", default: {}, null: false
    t.bigint "oauth_client_id", null: false
    t.bigint "owner_id", null: false
    t.string "owner_type", null: false
    t.string "provider", null: false
    t.string "refresh_error"
    t.integer "refresh_failure_count", default: 0, null: false
    t.string "refresh_lease_token"
    t.datetime "refresh_lease_until"
    t.string "resource"
    t.string "scopes"
    t.string "status", default: "pending", null: false
    t.string "token_type", default: "Bearer"
    t.datetime "updated_at", null: false
    t.index ["connected_by_id"], name: "index_oauth_credentials_on_connected_by_id"
    t.index ["mcp_server_id"], name: "index_oauth_credentials_on_mcp_server_id"
    t.index ["oauth_client_id"], name: "index_oauth_credentials_on_oauth_client_id"
    t.index ["owner_type", "owner_id", "oauth_client_id", "provider", "mcp_server_id"], name: "idx_oauth_credentials_unique_owner_client", unique: true, nulls_not_distinct: true
    t.index ["owner_type", "owner_id", "provider"], name: "idx_on_owner_type_owner_id_provider_1db0e9274f"
    t.index ["owner_type", "owner_id"], name: "index_oauth_credentials_on_owner"
    t.index ["status", "expires_at"], name: "index_oauth_credentials_on_status_and_expires_at"
  end

  create_table "oidc_signing_keys", force: :cascade do |t|
    t.string "kid", null: false
    t.text "encrypted_private_key", null: false
    t.jsonb "public_jwk", null: false
    t.string "state", null: false
    t.datetime "activated_at"
    t.datetime "retired_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["kid"], name: "index_oidc_signing_keys_on_kid", unique: true
    t.index ["state"], name: "index_oidc_signing_keys_one_current", unique: true, where: "((state)::text = 'current'::text)"
    t.check_constraint "state::text = ANY (ARRAY['next'::character varying, 'current'::character varying, 'retired'::character varying]::text[])", name: "oidc_signing_keys_state"
  end

  create_table "operator_actions", force: :cascade do |t|
    t.bigint "operator_id"
    t.string "operator_email", null: false
    t.string "endpoint", null: false
    t.string "http_method", null: false
    t.text "path", null: false
    t.integer "status", null: false
    t.string "subject_type"
    t.string "subject_id"
    t.string "subject_label"
    t.jsonb "request_params", default: {}, null: false
    t.jsonb "record_changes", default: {}, null: false
    t.string "remote_address"
    t.string "request_uuid"
    t.string "user_agent"
    t.datetime "created_at", null: false
    t.bigint "company_id"
    t.index ["company_id", "created_at"], name: "index_operator_actions_on_company_id_and_created_at"
    t.index ["created_at"], name: "index_operator_actions_on_created_at"
    t.index ["operator_id", "created_at"], name: "index_operator_actions_on_operator_id_and_created_at"
    t.index ["subject_type", "subject_id"], name: "index_operator_actions_on_subject_type_and_subject_id"
  end

  create_table "page_messages", force: :cascade do |t|
    t.bigint "page_id", null: false
    t.integer "n", null: false
    t.string "role", null: false
    t.string "author_name"
    t.bigint "user_id"
    t.text "body", null: false
    t.string "via", default: "page", null: false
    t.string "state", default: "queued", null: false
    t.integer "canvas_version"
    t.datetime "delivered_at"
    t.integer "conversation", default: 1, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.jsonb "notes", default: [], null: false
    t.integer "reply_to_n"
    t.index ["page_id", "n"], name: "index_page_messages_on_page_id_and_n", unique: true
    t.index ["page_id", "state"], name: "index_page_messages_on_page_id_and_state"
    t.index ["page_id"], name: "index_page_messages_on_page_id"
    t.index ["user_id"], name: "index_page_messages_on_user_id"
  end

  create_table "page_review_submissions", force: :cascade do |t|
    t.bigint "page_review_id", null: false
    t.bigint "user_id"
    t.string "reviewer_name", null: false
    t.boolean "verified", default: false, null: false
    t.string "verdict", default: "none", null: false
    t.text "note"
    t.jsonb "notes", default: [], null: false
    t.string "via", null: false
    t.datetime "delivered_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.integer "page_version"
    t.index ["page_review_id"], name: "index_page_review_submissions_on_page_review_id"
    t.index ["user_id"], name: "index_page_review_submissions_on_user_id"
  end

  create_table "page_reviews", force: :cascade do |t|
    t.bigint "page_id", null: false
    t.bigint "project_id", null: false
    t.bigint "session_id"
    t.bigint "step_run_id"
    t.bigint "workflow_run_id"
    t.bigint "board_task_id"
    t.bigint "gate_id"
    t.bigint "requested_by_id"
    t.text "note"
    t.string "mode", null: false
    t.string "state", default: "open", null: false
    t.string "verdict"
    t.integer "page_version", null: false
    t.bigint "closed_by_id"
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.string "closed_by_name"
    t.string "closed_reason"
    t.index ["board_task_id"], name: "index_page_reviews_on_board_task_id"
    t.index ["closed_by_id"], name: "index_page_reviews_on_closed_by_id"
    t.index ["gate_id"], name: "index_page_reviews_on_gate_id"
    t.index ["page_id"], name: "index_page_reviews_on_page_id"
    t.index ["page_id"], name: "index_page_reviews_one_open_per_page", unique: true, where: "((state)::text = 'open'::text)"
    t.index ["project_id", "state"], name: "index_page_reviews_on_project_id_and_state"
    t.index ["project_id"], name: "index_page_reviews_on_project_id"
    t.index ["requested_by_id"], name: "index_page_reviews_on_requested_by_id"
    t.index ["session_id"], name: "index_page_reviews_on_session_id"
    t.index ["step_run_id"], name: "index_page_reviews_on_step_run_id"
    t.index ["workflow_run_id"], name: "index_page_reviews_on_workflow_run_id"
  end

  create_table "page_versions", force: :cascade do |t|
    t.bigint "page_id", null: false
    t.integer "number", null: false
    t.jsonb "manifest", default: [], null: false
    t.bigint "byte_size", default: 0, null: false
    t.integer "file_count", default: 0, null: false
    t.string "source", null: false
    t.bigint "created_by_session_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_session_id"], name: "index_page_versions_on_created_by_session_id"
    t.index ["page_id", "number"], name: "index_page_versions_on_page_id_and_number", unique: true
    t.index ["page_id"], name: "index_page_versions_on_page_id"
  end

  create_table "pages", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.string "public_id", null: false
    t.string "title", null: false
    t.string "state", default: "enabled", null: false
    t.text "encrypted_password", null: false
    t.integer "password_version", default: 1, null: false
    t.boolean "chat_enabled", default: false, null: false
    t.string "chat_enabled_via"
    t.bigint "setup_step_id"
    t.text "brief"
    t.integer "suspend_after_minutes"
    t.bigint "owner_id"
    t.bigint "created_by_id"
    t.bigint "author_session_id"
    t.bigint "author_step_run_id"
    t.bigint "workflow_run_id"
    t.bigint "board_task_id"
    t.bigint "current_session_id"
    t.integer "latest_version", default: 0, null: false
    t.integer "message_seq", default: 0, null: false
    t.integer "conversation_number", default: 1, null: false
    t.integer "session_failures", default: 0, null: false
    t.datetime "expires_at"
    t.datetime "taken_down_at"
    t.string "taken_down_reason"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.boolean "app_open", default: false, null: false
    t.integer "app_generation", default: 0, null: false
    t.string "paused_reason"
    t.boolean "shared_with_company", default: false, null: false
    t.boolean "password_access", default: true, null: false
    t.index ["author_session_id"], name: "index_pages_on_author_session_id"
    t.index ["author_step_run_id"], name: "index_pages_on_author_step_run_id"
    t.index ["board_task_id"], name: "index_pages_on_board_task_id"
    t.index ["created_by_id"], name: "index_pages_on_created_by_id"
    t.index ["current_session_id"], name: "index_pages_on_current_session_id"
    t.index ["expires_at"], name: "index_pages_on_expires_at"
    t.index ["owner_id"], name: "index_pages_on_owner_id"
    t.index ["project_id"], name: "index_pages_on_project_id"
    t.index ["public_id"], name: "index_pages_on_public_id", unique: true
    t.index ["setup_step_id"], name: "index_pages_on_setup_step_id"
    t.index ["workflow_run_id"], name: "index_pages_on_workflow_run_id"
  end

  create_table "project_collaborators", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "project_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["project_id", "user_id"], name: "index_project_collaborators_on_project_id_and_user_id", unique: true
    t.index ["project_id"], name: "index_project_collaborators_on_project_id"
    t.index ["user_id"], name: "index_project_collaborators_on_user_id"
  end

  create_table "project_favorites", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "project_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["project_id"], name: "index_project_favorites_on_project_id"
    t.index ["user_id", "project_id"], name: "index_project_favorites_on_user_id_and_project_id", unique: true
    t.index ["user_id"], name: "index_project_favorites_on_user_id"
  end

  create_table "project_team_members", force: :cascade do |t|
    t.bigint "project_team_id", null: false
    t.bigint "user_id", null: false
    t.integer "position", default: 0, null: false
    t.bigint "added_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["added_by_id"], name: "index_project_team_members_on_added_by_id"
    t.index ["project_team_id", "user_id"], name: "index_project_team_members_on_project_team_id_and_user_id", unique: true
    t.index ["project_team_id"], name: "index_project_team_members_on_project_team_id"
    t.index ["user_id"], name: "index_project_team_members_on_user_id"
  end

  create_table "project_teams", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.string "name", null: false
    t.string "strategy", default: "priority", null: false
    t.bigint "last_picked_user_id"
    t.bigint "created_by_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["created_by_id"], name: "index_project_teams_on_created_by_id"
    t.index ["project_id", "name"], name: "index_project_teams_on_project_id_and_name", unique: true
    t.index ["project_id"], name: "index_project_teams_on_project_id"
  end

  create_table "project_trackers", force: :cascade do |t|
    t.string "access", default: "read_write", null: false
    t.datetime "created_at", null: false
    t.string "external_scope_id", null: false
    t.string "external_scope_key"
    t.string "handle", null: false
    t.bigint "integration_id", null: false
    t.string "name", null: false
    t.boolean "primary", default: false, null: false
    t.bigint "project_id", null: false
    t.string "provider", null: false
    t.jsonb "settings", default: {}, null: false
    t.string "status", default: "active", null: false
    t.datetime "updated_at", null: false
    t.index ["integration_id"], name: "index_project_trackers_on_integration_id"
    t.index ["project_id", "handle"], name: "idx_project_trackers_handle", unique: true
    t.index ["project_id", "integration_id", "external_scope_id"], name: "idx_project_trackers_scope", unique: true
    t.index ["project_id"], name: "idx_project_trackers_one_primary", unique: true, where: "\"primary\""
  end

  create_table "projects", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.text "description"
    t.string "name", null: false
    t.bigint "owner_id", null: false
    t.string "preferred_artifacts_language", default: "en"
    t.jsonb "settings", default: {}, null: false
    t.string "slug", null: false
    t.string "state", null: false
    t.datetime "updated_at", null: false
    t.string "worker_priority", default: "normal", null: false
    t.string "queue_order", default: "arrival", null: false
    t.string "visibility", default: "company_admins", null: false
    t.integer "last_task_number", default: 0, null: false
    t.index ["company_id", "name"], name: "index_projects_on_company_id_and_name", unique: true
    t.index ["company_id", "slug"], name: "index_projects_on_company_id_and_slug", unique: true
    t.index ["company_id"], name: "index_projects_on_company_id"
    t.index ["id", "company_id"], name: "index_projects_on_id_and_company_id", unique: true
    t.index ["owner_id"], name: "index_projects_on_owner_id"
    t.index ["state"], name: "index_projects_on_state"
  end

  create_table "pull_request_operations", force: :cascade do |t|
    t.bigint "integration_id", null: false
    t.bigint "repository_id", null: false
    t.string "operation", null: false
    t.string "operation_key", null: false
    t.string "request_digest", null: false
    t.string "state", default: "pending", null: false
    t.jsonb "result", default: {}, null: false
    t.string "error_code"
    t.string "pull_request_number"
    t.bigint "terminal_session_id"
    t.bigint "workflow_run_id"
    t.bigint "workflow_id"
    t.bigint "user_id"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "acting_user_id"
    t.index ["integration_id", "operation_key"], name: "idx_pull_request_operations_key", unique: true
    t.index ["repository_id", "pull_request_number"], name: "idx_on_repository_id_pull_request_number_59fcb5ad05"
  end

  create_table "received_webhooks", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "event_type"
    t.string "idempotency_key", null: false
    t.jsonb "raw_payload", default: {}, null: false
    t.string "status", default: "received", null: false
    t.datetime "updated_at", null: false
    t.bigint "webhook_endpoint_id", null: false
    t.index ["webhook_endpoint_id", "idempotency_key"], name: "index_received_webhooks_on_endpoint_and_idempotency_key", unique: true
    t.index ["webhook_endpoint_id"], name: "index_received_webhooks_on_webhook_endpoint_id"
  end

  create_table "release_announcements", force: :cascade do |t|
    t.string "version", null: false
    t.string "versions", default: [], null: false, array: true
    t.integer "notified_count", default: 0, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["version"], name: "index_release_announcements_on_version", unique: true
  end

  create_table "repositories", force: :cascade do |t|
    t.string "clone_url", null: false
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.text "description"
    t.text "encrypted_webhook_secret"
    t.string "external_id"
    t.string "external_organization_id"
    t.string "external_project_id"
    t.string "full_name", null: false
    t.bigint "gitlab_hook_id"
    t.bigint "integration_id"
    t.boolean "is_private", default: false
    t.datetime "last_fetched_at"
    t.bigint "project_id"
    t.text "purpose"
    t.bigint "scope_id", null: false
    t.string "scope_type", null: false
    t.string "source_branch", default: "main", null: false
    t.datetime "updated_at", null: false
    t.string "webhook_secret"
    t.index ["company_id"], name: "index_repositories_on_company_id"
    t.index ["integration_id"], name: "index_repositories_on_integration_id"
    t.index ["project_id"], name: "index_repositories_on_project_id"
    t.index ["scope_type", "scope_id", "external_organization_id", "external_project_id", "external_id"], name: "idx_repositories_external_identity", unique: true, where: "(external_id IS NOT NULL)"
    t.index ["scope_type", "scope_id", "full_name"], name: "idx_repositories_scope_full_name", unique: true
    t.index ["scope_type", "scope_id"], name: "index_repositories_on_scope_type_and_scope_id"
    t.index ["webhook_secret"], name: "index_repositories_on_webhook_secret", unique: true
  end

  add_check_constraint "repositories", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL", name: "repositories_tenant_columns", validate: false

  create_table "runner_credentials", force: :cascade do |t|
    t.bigint "runner_id", null: false
    t.bigint "company_id", null: false
    t.bigint "runner_environment_id"
    t.string "kind", null: false
    t.string "token_digest", null: false
    t.uuid "family_id"
    t.datetime "expires_at", null: false
    t.datetime "used_at"
    t.datetime "revoked_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "rotated_from_id"
    t.bigint "created_by_id"
    t.index ["company_id"], name: "index_runner_credentials_on_company_id"
    t.index ["created_by_id"], name: "index_runner_credentials_on_created_by_id"
    t.index ["family_id"], name: "index_runner_credentials_on_family_id"
    t.index ["rotated_from_id"], name: "index_runner_credentials_on_rotated_from_id"
    t.index ["runner_environment_id"], name: "index_runner_credentials_on_runner_environment_id"
    t.index ["runner_id"], name: "index_runner_credentials_on_runner_id"
    t.index ["token_digest"], name: "index_runner_credentials_on_token_digest", unique: true
  end

  create_table "runner_environments", force: :cascade do |t|
    t.bigint "runner_id", null: false
    t.bigint "company_id", null: false
    t.string "key", null: false
    t.string "origin", null: false
    t.string "display_name"
    t.string "state", null: false
    t.string "state_reason"
    t.string "os"
    t.string "arch"
    t.jsonb "facts", default: {}, null: false
    t.string "runner_version"
    t.string "protocol_version"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "current_session_id"
    t.bigint "op_sequence", default: 0, null: false
    t.boolean "auto_update", default: true, null: false
    t.datetime "last_heartbeat_at"
    t.string "first_seen_ip"
    t.bigint "created_by_id"
    t.string "external_id"
    t.datetime "boot_started_at"
    t.index ["company_id"], name: "index_runner_environments_on_company_id"
    t.index ["created_by_id"], name: "index_runner_environments_on_created_by_id"
    t.index ["current_session_id"], name: "index_runner_environments_on_current_session_id", unique: true
    t.index ["id", "runner_id"], name: "index_runner_environments_on_id_and_runner_id", unique: true
    t.index ["runner_id", "external_id"], name: "index_runner_environments_on_runner_id_and_external_id", unique: true, where: "(external_id IS NOT NULL)"
    t.index ["runner_id", "key"], name: "index_runner_environments_on_runner_id_and_key", unique: true
    t.index ["runner_id"], name: "index_runner_environments_on_runner_id"
  end

  create_table "runner_operations", force: :cascade do |t|
    t.bigint "runner_id", null: false
    t.bigint "company_id", null: false
    t.bigint "runner_environment_id", null: false
    t.bigint "sequence", null: false
    t.string "op", null: false
    t.text "encrypted_payload"
    t.string "state", null: false
    t.text "encrypted_result"
    t.datetime "deadline_at", null: false
    t.datetime "delivered_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "terminal_session_id"
    t.index ["company_id"], name: "index_runner_operations_on_company_id"
    t.index ["runner_environment_id", "sequence"], name: "index_runner_operations_on_runner_environment_id_and_sequence", unique: true
    t.index ["runner_id"], name: "index_runner_operations_on_runner_id"
    t.index ["state", "completed_at"], name: "index_runner_operations_on_state_and_completed_at"
    t.index ["terminal_session_id"], name: "index_runner_operations_on_terminal_session_id"
  end

  create_table "runners", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.bigint "project_id"
    t.string "name", null: false
    t.string "runner_type", null: false
    t.string "status", default: "pending", null: false
    t.string "status_reason"
    t.bigint "integration_id"
    t.jsonb "config", default: {}, null: false
    t.integer "max_concurrency", null: false
    t.integer "max_environments"
    t.string "reuse_policy", null: false
    t.jsonb "capabilities", default: {}, null: false
    t.jsonb "health", default: {}, null: false
    t.datetime "last_seen_at"
    t.bigint "created_by_id"
    t.datetime "disabled_at"
    t.datetime "revoked_at"
    t.datetime "deleted_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index "company_id, COALESCE(project_id, (0)::bigint), lower((name)::text)", name: "index_runners_on_scope_and_name", unique: true, where: "(deleted_at IS NULL)"
    t.index ["company_id"], name: "index_runners_on_company_id"
    t.index ["created_by_id"], name: "index_runners_on_created_by_id"
    t.index ["id", "company_id"], name: "index_runners_on_id_and_company_id", unique: true
    t.index ["integration_id"], name: "index_runners_on_integration_id"
    t.index ["project_id"], name: "index_runners_on_project_id"
    t.check_constraint "runner_type::text = 'coder'::text AND (integration_id IS NOT NULL OR deleted_at IS NOT NULL) OR runner_type::text <> 'coder'::text AND integration_id IS NULL", name: "runners_coder_integration"
    t.check_constraint "max_concurrency > 0", name: "runners_max_concurrency_positive"
    t.check_constraint "max_environments IS NULL OR max_environments > 0", name: "runners_max_environments_positive"
    t.check_constraint "runner_type::text <> 'manual'::text OR max_environments IS NULL", name: "runners_manual_no_pool_size"
  end

  create_table "scim_configurations", force: :cascade do |t|
    t.bigint "company_id", null: false
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.bigint "identity_provider_id"
    t.datetime "last_seen_at"
    t.string "token_digest", null: false
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_scim_configurations_on_company_id", unique: true
    t.index ["identity_provider_id"], name: "index_scim_configurations_on_identity_provider_id"
    t.index ["token_digest"], name: "index_scim_configurations_on_token_digest", unique: true
  end

  create_table "session_admission_policies", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.boolean "enabled", default: true, null: false
    t.boolean "paused", default: false, null: false
    t.integer "revision", default: 1, null: false
    t.datetime "updated_at", null: false
    t.check_constraint "id = 1", name: "valid_session_policy"
  end

  create_table "session_admission_pools", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "key", null: false
    t.integer "limit", null: false
    t.integer "policy_revision", null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_session_admission_pools_on_key", unique: true
    t.check_constraint "\"limit\" > 0", name: "positive_session_pool_limit"
  end

  create_table "session_admissions", force: :cascade do |t|
    t.datetime "admitted_at"
    t.string "claim_token"
    t.datetime "claimed_at"
    t.datetime "created_at", null: false
    t.text "last_error"
    t.integer "launch_attempts", default: 0, null: false
    t.string "launch_state", default: "pending", null: false
    t.string "permit_token"
    t.jsonb "phase_state", default: {}, null: false
    t.datetime "released_at"
    t.string "runtime_id"
    t.string "runtime_kind"
    t.bigint "session_admission_pool_id", null: false
    t.datetime "stop_requested_at"
    t.bigint "terminal_session_id", null: false
    t.datetime "updated_at", null: false
    t.string "wait_reason", default: "concurrency_limit"
    t.integer "queue_class", limit: 2, default: 2, null: false
    t.integer "order_bucket", limit: 2, default: 0, null: false
    t.bigint "order_key", default: 0, null: false
    t.index ["permit_token"], name: "index_session_admissions_on_permit_token", unique: true
    t.index ["released_at"], name: "index_session_admissions_on_released_at"
    t.index ["runtime_id"], name: "index_session_admissions_on_runner_runtime_id", where: "((runtime_kind)::text = 'ContainerRuntime::RunnerRuntime'::text)"
    t.index ["session_admission_pool_id", "id"], name: "session_admission_fifo", where: "(released_at IS NULL)"
    t.index ["session_admission_pool_id", "queue_class", "order_bucket", "order_key", "id"], name: "session_admission_order", where: "((released_at IS NULL) AND (admitted_at IS NULL))"
    t.index ["session_admission_pool_id"], name: "index_session_admissions_on_session_admission_pool_id"
    t.index ["terminal_session_id"], name: "index_session_admissions_on_terminal_session_id", unique: true
  end

  create_table "session_checkpoints", force: :cascade do |t|
    t.bigint "terminal_session_id", null: false
    t.text "archive_data"
    t.bigint "byte_size"
    t.jsonb "manifest", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["terminal_session_id"], name: "index_session_checkpoints_on_terminal_session_id", unique: true
  end

  create_table "session_concurrency_limits", force: :cascade do |t|
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.integer "max_sessions"
    t.bigint "project_id"
    t.bigint "scope_id", null: false
    t.string "scope_type", null: false
    t.datetime "updated_at", null: false
    t.integer "guaranteed_sessions"
    t.boolean "set_before_split", default: false, null: false
    t.index ["company_id"], name: "index_session_concurrency_limits_on_company_id"
    t.index ["project_id"], name: "index_session_concurrency_limits_on_project_id"
    t.index ["scope_type", "scope_id"], name: "index_session_concurrency_limits_on_scope_type_and_scope_id", unique: true
    t.check_constraint "(scope_type::text = ANY (ARRAY['Project'::character varying, 'Company'::character varying]::text[])) AND (max_sessions IS NULL OR max_sessions > 0) AND (guaranteed_sessions IS NULL OR guaranteed_sessions > 0) AND (scope_type::text = 'Project'::text OR max_sessions IS NOT NULL AND guaranteed_sessions IS NULL) AND (max_sessions IS NOT NULL OR guaranteed_sessions IS NOT NULL) AND (max_sessions IS NULL OR guaranteed_sessions IS NULL OR guaranteed_sessions <= max_sessions)", name: "valid_session_scope_limit"
  end

  add_check_constraint "session_concurrency_limits", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL OR scope_type::text = 'Company'::text AND project_id IS NULL AND company_id = scope_id", name: "session_concurrency_limits_tenant_columns", validate: false

  create_table "session_config_items", id: false, force: :cascade do |t|
    t.bigint "config_item_id", null: false
    t.bigint "terminal_session_id", null: false
    t.index ["config_item_id"], name: "index_session_config_items_on_config_item_id"
    t.index ["terminal_session_id", "config_item_id"], name: "index_session_config_items_on_session_and_item", unique: true
  end

  create_table "session_input_assets", id: false, force: :cascade do |t|
    t.bigint "asset_id", null: false
    t.bigint "terminal_session_id", null: false
    t.index ["terminal_session_id", "asset_id"], name: "index_session_input_assets_on_terminal_session_id_and_asset_id", unique: true
  end

  create_table "session_integrations", id: false, force: :cascade do |t|
    t.bigint "integration_id", null: false
    t.bigint "terminal_session_id", null: false
    t.index ["integration_id"], name: "index_session_integrations_on_integration_id"
    t.index ["terminal_session_id", "integration_id"], name: "index_session_integrations_on_pair", unique: true
  end

  create_table "session_logs", force: :cascade do |t|
    t.string "content_type"
    t.datetime "created_at", null: false
    t.text "file_data"
    t.bigint "file_size"
    t.string "name", null: false
    t.bigint "terminal_session_id", null: false
    t.datetime "updated_at", null: false
    t.index ["terminal_session_id"], name: "index_session_logs_on_terminal_session_id"
  end

  create_table "session_mcp_servers", id: false, force: :cascade do |t|
    t.bigint "mcp_server_id", null: false
    t.bigint "terminal_session_id", null: false
    t.index ["terminal_session_id", "mcp_server_id"], name: "idx_on_terminal_session_id_mcp_server_id_84ce6e54b4", unique: true
  end

  create_table "session_pages", force: :cascade do |t|
    t.bigint "terminal_session_id", null: false
    t.bigint "page_id", null: false
    t.string "access", default: "read", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["page_id"], name: "index_session_pages_on_page_id"
    t.index ["terminal_session_id", "page_id"], name: "index_session_pages_on_terminal_session_id_and_page_id", unique: true
    t.index ["terminal_session_id"], name: "index_session_pages_on_terminal_session_id"
  end

  create_table "session_repositories", id: false, force: :cascade do |t|
    t.bigint "repository_id", null: false
    t.bigint "terminal_session_id", null: false
    t.index ["terminal_session_id", "repository_id"], name: "idx_on_terminal_session_id_repository_id_6a57113eb8", unique: true
  end

  create_table "session_runtime_operations", force: :cascade do |t|
    t.datetime "absent_since"
    t.datetime "created_at", null: false
    t.text "error"
    t.string "phase", null: false
    t.jsonb "result", default: {}, null: false
    t.bigint "session_admission_id", null: false
    t.string "state", default: "in_flight", null: false
    t.datetime "updated_at", null: false
    t.index ["session_admission_id", "phase"], name: "session_runtime_phase_once", unique: true
    t.index ["session_admission_id"], name: "index_session_runtime_operations_on_session_admission_id"
  end

  create_table "session_skills", id: false, force: :cascade do |t|
    t.bigint "skill_id", null: false
    t.bigint "terminal_session_id", null: false
    t.index ["terminal_session_id", "skill_id"], name: "index_session_skills_on_terminal_session_id_and_skill_id", unique: true
  end

  create_table "session_tool_stats", force: :cascade do |t|
    t.integer "calls", default: 0, null: false
    t.datetime "created_at", null: false
    t.bigint "duration_ms", default: 0, null: false
    t.integer "failures", default: 0, null: false
    t.datetime "first_called_at", null: false
    t.datetime "last_called_at", null: false
    t.string "source", default: "platform", null: false
    t.bigint "step_run_id"
    t.bigint "terminal_session_id", null: false
    t.string "tool_name", null: false
    t.datetime "updated_at", null: false
    t.index ["step_run_id"], name: "index_session_tool_stats_on_step_run_id"
    t.index ["terminal_session_id", "source", "tool_name"], name: "index_session_tool_stats_on_session_source_tool", unique: true
  end

  create_table "session_tools", id: false, force: :cascade do |t|
    t.bigint "terminal_session_id", null: false
    t.bigint "tool_id", null: false
    t.index ["terminal_session_id", "tool_id"], name: "index_session_tools_on_terminal_session_id_and_tool_id", unique: true
  end

  create_table "session_trackers", id: false, force: :cascade do |t|
    t.bigint "project_tracker_id", null: false
    t.bigint "terminal_session_id", null: false
    t.index ["project_tracker_id"], name: "index_session_trackers_on_project_tracker_id"
    t.index ["terminal_session_id", "project_tracker_id"], name: "index_session_trackers_on_pair", unique: true
  end

  create_table "skills", force: :cascade do |t|
    t.datetime "archived_at"
    t.bigint "company_id"
    t.text "content"
    t.string "content_hash"
    t.datetime "created_at", null: false
    t.integer "current_version_number", default: 0, null: false
    t.text "description"
    t.jsonb "files", default: {}, null: false
    t.integer "install_count", default: 0
    t.string "name", null: false
    t.string "origin", default: "registry", null: false
    t.string "package"
    t.bigint "project_id"
    t.bigint "scope_id"
    t.string "scope_type"
    t.string "source"
    t.string "source_url"
    t.string "title"
    t.datetime "updated_at", null: false
    t.index ["company_id"], name: "index_skills_on_company_id"
    t.index ["origin"], name: "index_skills_on_origin"
    t.index ["package"], name: "index_skills_on_package"
    t.index ["project_id"], name: "index_skills_on_project_id"
    t.index ["scope_type", "scope_id", "name"], name: "index_skills_on_scope_type_and_scope_id_and_name", unique: true, where: "(archived_at IS NULL)", nulls_not_distinct: true
    t.index ["scope_type", "scope_id"], name: "index_skills_on_scope_type_and_scope_id"
  end

  add_check_constraint "skills", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL", name: "skills_tenant_columns", validate: false

  create_table "solid_queue_blocked_executions", force: :cascade do |t|
    t.string "concurrency_key", null: false
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.index ["concurrency_key", "priority", "job_id"], name: "index_solid_queue_blocked_executions_for_release"
    t.index ["expires_at", "concurrency_key"], name: "index_solid_queue_blocked_executions_for_maintenance"
    t.index ["job_id"], name: "index_solid_queue_blocked_executions_on_job_id", unique: true
  end

  create_table "solid_queue_claimed_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.bigint "process_id"
    t.index ["job_id"], name: "index_solid_queue_claimed_executions_on_job_id", unique: true
    t.index ["process_id", "job_id"], name: "index_solid_queue_claimed_executions_on_process_id_and_job_id"
  end

  create_table "solid_queue_failed_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "error"
    t.bigint "job_id", null: false
    t.index ["job_id"], name: "index_solid_queue_failed_executions_on_job_id", unique: true
  end

  create_table "solid_queue_jobs", force: :cascade do |t|
    t.string "active_job_id"
    t.text "arguments"
    t.string "class_name", null: false
    t.string "concurrency_key"
    t.datetime "created_at", null: false
    t.datetime "finished_at"
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.datetime "scheduled_at"
    t.datetime "updated_at", null: false
    t.index ["active_job_id"], name: "index_solid_queue_jobs_on_active_job_id"
    t.index ["class_name"], name: "index_solid_queue_jobs_on_class_name"
    t.index ["finished_at"], name: "index_solid_queue_jobs_on_finished_at"
    t.index ["queue_name", "finished_at"], name: "index_solid_queue_jobs_for_filtering"
    t.index ["scheduled_at", "finished_at"], name: "index_solid_queue_jobs_for_alerting"
  end

  create_table "solid_queue_pauses", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "queue_name", null: false
    t.index ["queue_name"], name: "index_solid_queue_pauses_on_queue_name", unique: true
  end

  create_table "solid_queue_processes", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "hostname"
    t.string "kind", null: false
    t.datetime "last_heartbeat_at", null: false
    t.text "metadata"
    t.string "name", null: false
    t.integer "pid", null: false
    t.bigint "supervisor_id"
    t.index ["last_heartbeat_at"], name: "index_solid_queue_processes_on_last_heartbeat_at"
    t.index ["name", "supervisor_id"], name: "index_solid_queue_processes_on_name_and_supervisor_id", unique: true
    t.index ["supervisor_id"], name: "index_solid_queue_processes_on_supervisor_id"
  end

  create_table "solid_queue_ready_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.index ["job_id"], name: "index_solid_queue_ready_executions_on_job_id", unique: true
    t.index ["priority", "job_id"], name: "index_solid_queue_poll_all"
    t.index ["queue_name", "priority", "job_id"], name: "index_solid_queue_poll_by_queue"
  end

  create_table "solid_queue_recurring_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.datetime "run_at", null: false
    t.string "task_key", null: false
    t.index ["job_id"], name: "index_solid_queue_recurring_executions_on_job_id", unique: true
    t.index ["task_key", "run_at"], name: "index_solid_queue_recurring_executions_on_task_key_and_run_at", unique: true
  end

  create_table "solid_queue_recurring_tasks", force: :cascade do |t|
    t.text "arguments"
    t.string "class_name"
    t.string "command", limit: 2048
    t.datetime "created_at", null: false
    t.text "description"
    t.string "key", null: false
    t.integer "priority", default: 0
    t.string "queue_name"
    t.string "schedule", null: false
    t.boolean "static", default: true, null: false
    t.datetime "updated_at", null: false
    t.index ["key"], name: "index_solid_queue_recurring_tasks_on_key", unique: true
    t.index ["static"], name: "index_solid_queue_recurring_tasks_on_static"
  end

  create_table "solid_queue_scheduled_executions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "job_id", null: false
    t.integer "priority", default: 0, null: false
    t.string "queue_name", null: false
    t.datetime "scheduled_at", null: false
    t.index ["job_id"], name: "index_solid_queue_scheduled_executions_on_job_id", unique: true
    t.index ["scheduled_at", "priority", "job_id"], name: "index_solid_queue_dispatch_all"
  end

  create_table "solid_queue_semaphores", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "expires_at", null: false
    t.string "key", null: false
    t.datetime "updated_at", null: false
    t.integer "value", default: 1, null: false
    t.index ["expires_at"], name: "index_solid_queue_semaphores_on_expires_at"
    t.index ["key", "value"], name: "index_solid_queue_semaphores_on_key_and_value"
    t.index ["key"], name: "index_solid_queue_semaphores_on_key", unique: true
  end

  create_table "step_resource_links", force: :cascade do |t|
    t.bigint "step_id", null: false
    t.bigint "tool_id"
    t.bigint "skill_id"
    t.bigint "mcp_server_id"
    t.bigint "asset_id"
    t.bigint "repository_id"
    t.bigint "config_item_id"
    t.integer "position", null: false
    t.bigint "aws_oidc_role_id"
    t.bigint "integration_id"
    t.bigint "project_tracker_id"
    t.bigint "google_role_id"
    t.bigint "azure_role_id"
    t.bigint "page_id"
    t.string "page_access"
    t.jsonb "mcp_allowed_tools"
    t.index ["asset_id"], name: "index_step_resource_links_on_asset_id", where: "(asset_id IS NOT NULL)"
    t.index ["aws_oidc_role_id"], name: "index_step_resource_links_on_aws_oidc_role_id", where: "(aws_oidc_role_id IS NOT NULL)"
    t.index ["azure_role_id"], name: "index_step_resource_links_on_azure_role_id", where: "(azure_role_id IS NOT NULL)"
    t.index ["config_item_id"], name: "index_step_resource_links_on_config_item_id", where: "(config_item_id IS NOT NULL)"
    t.index ["google_role_id"], name: "index_step_resource_links_on_google_role_id", where: "(google_role_id IS NOT NULL)"
    t.index ["integration_id"], name: "index_step_resource_links_on_integration_id", where: "(integration_id IS NOT NULL)"
    t.index ["mcp_server_id"], name: "index_step_resource_links_on_mcp_server_id", where: "(mcp_server_id IS NOT NULL)"
    t.index ["page_id"], name: "index_step_resource_links_on_page_id", where: "(page_id IS NOT NULL)"
    t.index ["project_tracker_id"], name: "index_step_resource_links_on_project_tracker_id", where: "(project_tracker_id IS NOT NULL)"
    t.index ["repository_id"], name: "index_step_resource_links_on_repository_id", where: "(repository_id IS NOT NULL)"
    t.index ["skill_id"], name: "index_step_resource_links_on_skill_id", where: "(skill_id IS NOT NULL)"
    t.index ["step_id", "asset_id"], name: "index_step_resource_links_on_step_id_and_asset_id", unique: true, where: "(asset_id IS NOT NULL)"
    t.index ["step_id", "aws_oidc_role_id"], name: "index_step_resource_links_on_step_id_and_aws_oidc_role_id", unique: true, where: "(aws_oidc_role_id IS NOT NULL)"
    t.index ["step_id", "azure_role_id"], name: "index_step_resource_links_on_step_id_and_azure_role_id", unique: true, where: "(azure_role_id IS NOT NULL)"
    t.index ["step_id", "config_item_id"], name: "index_step_resource_links_on_step_id_and_config_item_id", unique: true, where: "(config_item_id IS NOT NULL)"
    t.index ["step_id", "google_role_id"], name: "index_step_resource_links_on_step_id_and_google_role_id", unique: true, where: "(google_role_id IS NOT NULL)"
    t.index ["step_id", "integration_id"], name: "index_step_resource_links_on_step_id_and_integration_id", unique: true, where: "(integration_id IS NOT NULL)"
    t.index ["step_id", "mcp_server_id"], name: "index_step_resource_links_on_step_id_and_mcp_server_id", unique: true, where: "(mcp_server_id IS NOT NULL)"
    t.index ["step_id", "page_id"], name: "index_step_resource_links_on_step_id_and_page_id", unique: true, where: "(page_id IS NOT NULL)"
    t.index ["step_id", "project_tracker_id"], name: "index_step_resource_links_on_step_id_and_project_tracker_id", unique: true, where: "(project_tracker_id IS NOT NULL)"
    t.index ["step_id", "repository_id"], name: "index_step_resource_links_on_step_id_and_repository_id", unique: true, where: "(repository_id IS NOT NULL)"
    t.index ["step_id", "skill_id"], name: "index_step_resource_links_on_step_id_and_skill_id", unique: true, where: "(skill_id IS NOT NULL)"
    t.index ["step_id", "tool_id"], name: "index_step_resource_links_on_step_id_and_tool_id", unique: true, where: "(tool_id IS NOT NULL)"
    t.index ["step_id"], name: "index_step_resource_links_on_step_id"
    t.index ["tool_id"], name: "index_step_resource_links_on_tool_id", where: "(tool_id IS NOT NULL)"
    t.check_constraint "num_nonnulls(tool_id, skill_id, mcp_server_id, asset_id, repository_id, config_item_id, aws_oidc_role_id, integration_id, project_tracker_id, google_role_id, azure_role_id, page_id) = 1", name: "step_resource_links_one_resource"
  end

  create_table "step_runs", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.string "error_category"
    t.jsonb "error_history", default: [], null: false
    t.text "error_message"
    t.integer "retry_count", default: 0, null: false
    t.string "skip_reason"
    t.datetime "started_at"
    t.string "state", default: "pending", null: false
    t.bigint "step_id", null: false
    t.text "step_note"
    t.bigint "terminal_session_id"
    t.datetime "updated_at", null: false
    t.bigint "workflow_run_id", null: false
    t.bigint "workflow_version_id"
    t.bigint "runner_id"
    t.index ["runner_id"], name: "index_step_runs_on_runner_id"
    t.index ["step_id"], name: "index_step_runs_on_step_id"
    t.index ["terminal_session_id"], name: "index_step_runs_on_terminal_session_id"
    t.index ["workflow_run_id", "state"], name: "index_step_runs_on_workflow_run_id_and_state"
    t.index ["workflow_run_id"], name: "index_step_runs_on_workflow_run_id"
    t.index ["workflow_version_id"], name: "index_step_runs_on_workflow_version_id", where: "(workflow_version_id IS NOT NULL)"
  end

  create_table "steps", force: :cascade do |t|
    t.bigint "agent_id"
    t.boolean "allow_non_interactive", default: false, null: false
    t.boolean "bmad_enabled", default: false, null: false
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.jsonb "depends_on_step_ids", default: [], null: false
    t.jsonb "input_asset_specs", default: [], null: false
    t.text "instructions"
    t.integer "max_retries", default: 0, null: false
    t.string "name", null: false
    t.string "on_failure", default: "fail", null: false
    t.jsonb "output_asset_specs", default: [], null: false
    t.integer "position", null: false
    t.string "preferred_model"
    t.string "reasoning_effort"
    t.string "required_agent_runtime"
    t.string "skip_policy", default: "never", null: false
    t.datetime "updated_at", null: false
    t.bigint "workflow_id", null: false
    t.bigint "origin_step_id"
    t.bigint "runner_id"
    t.string "interface"
    t.index ["agent_id"], name: "index_steps_on_agent_id"
    t.index ["deleted_at"], name: "index_steps_on_deleted_at"
    t.index ["origin_step_id"], name: "index_steps_on_origin_step_id", where: "(origin_step_id IS NOT NULL)"
    t.index ["runner_id"], name: "index_steps_on_runner_id"
    t.index ["workflow_id", "position"], name: "index_steps_on_workflow_id_and_position", unique: true
    t.index ["workflow_id"], name: "index_steps_on_workflow_id"
  end

  create_table "sub_step_runs", force: :cascade do |t|
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.jsonb "data"
    t.text "note"
    t.datetime "started_at"
    t.string "state"
    t.bigint "step_run_id", null: false
    t.bigint "sub_step_id", null: false
    t.datetime "updated_at", null: false
    t.index ["step_run_id"], name: "index_sub_step_runs_on_step_run_id"
    t.index ["sub_step_id"], name: "index_sub_step_runs_on_sub_step_id"
  end

  create_table "sub_steps", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.text "instructions"
    t.string "name", null: false
    t.integer "position", null: false
    t.boolean "required", default: true, null: false
    t.bigint "step_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "origin_sub_step_id"
    t.index ["deleted_at"], name: "index_sub_steps_on_deleted_at"
    t.index ["origin_sub_step_id"], name: "index_sub_steps_on_origin_sub_step_id", where: "(origin_sub_step_id IS NOT NULL)"
    t.index ["step_id", "position"], name: "index_sub_steps_on_step_id_and_position"
    t.index ["step_id"], name: "index_sub_steps_on_step_id"
  end

  create_table "task_assets", force: :cascade do |t|
    t.bigint "author_id"
    t.string "author_type", default: "human", null: false
    t.bigint "board_task_id", null: false
    t.datetime "created_at", null: false
    t.text "file_data"
    t.string "name", null: false
    t.string "public_token"
    t.datetime "shared_at"
    t.bigint "shared_by_id"
    t.bigint "shared_in_session_id"
    t.string "tags", default: [], array: true
    t.datetime "updated_at", null: false
    t.string "source", default: "upload", null: false
    t.string "content_sha256"
    t.index ["author_id"], name: "index_task_assets_on_author_id"
    t.index ["board_task_id"], name: "index_task_assets_on_board_task_id"
    t.index ["public_token"], name: "index_task_assets_on_public_token", unique: true, where: "(public_token IS NOT NULL)"
    t.index ["shared_by_id"], name: "index_task_assets_on_shared_by_id", where: "(shared_by_id IS NOT NULL)"
    t.index ["shared_in_session_id"], name: "index_task_assets_on_shared_in_session_id", where: "(shared_in_session_id IS NOT NULL)"
  end

  create_table "task_budget_defaults", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "project_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "workflow_id"
    t.bigint "cost_budget"
    t.bigint "runs_budget"
    t.bigint "time_budget"
    t.bigint "tokens_budget"
    t.index ["project_id", "workflow_id"], name: "index_task_budget_defaults_per_workflow", unique: true, where: "(workflow_id IS NOT NULL)"
    t.index ["project_id"], name: "index_task_budget_defaults_on_project_id"
    t.index ["project_id"], name: "index_task_budget_defaults_whole_task", unique: true, where: "(workflow_id IS NULL)"
    t.index ["workflow_id"], name: "index_task_budget_defaults_on_workflow_id"
    t.check_constraint "cost_budget IS NULL OR cost_budget > 0", name: "task_budget_defaults_cost_positive"
    t.check_constraint "runs_budget IS NULL OR runs_budget > 0", name: "task_budget_defaults_runs_positive"
    t.check_constraint "time_budget IS NULL OR time_budget > 0", name: "task_budget_defaults_time_positive"
    t.check_constraint "tokens_budget IS NULL OR tokens_budget > 0", name: "task_budget_defaults_tokens_positive"
  end

  create_table "task_budgets", force: :cascade do |t|
    t.bigint "board_task_id", null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "workflow_id"
    t.bigint "cost_budget"
    t.bigint "runs_budget"
    t.bigint "time_budget"
    t.bigint "tokens_budget"
    t.bigint "cost_spend", default: 0, null: false
    t.bigint "runs_spend", default: 0, null: false
    t.bigint "time_spend", default: 0, null: false
    t.bigint "tokens_spend", default: 0, null: false
    t.boolean "cost_unlimited", default: false, null: false
    t.boolean "runs_unlimited", default: false, null: false
    t.boolean "time_unlimited", default: false, null: false
    t.boolean "tokens_unlimited", default: false, null: false
    t.index ["board_task_id", "workflow_id"], name: "index_task_budgets_per_workflow", unique: true, where: "(workflow_id IS NOT NULL)"
    t.index ["board_task_id"], name: "index_task_budgets_on_board_task_id"
    t.index ["board_task_id"], name: "index_task_budgets_whole_task", unique: true, where: "(workflow_id IS NULL)"
    t.index ["workflow_id"], name: "index_task_budgets_on_workflow_id"
    t.check_constraint "NOT cost_unlimited OR cost_budget IS NULL", name: "task_budgets_cost_unlimited_exclusive"
    t.check_constraint "NOT runs_unlimited OR runs_budget IS NULL", name: "task_budgets_runs_unlimited_exclusive"
    t.check_constraint "NOT time_unlimited OR time_budget IS NULL", name: "task_budgets_time_unlimited_exclusive"
    t.check_constraint "NOT tokens_unlimited OR tokens_budget IS NULL", name: "task_budgets_tokens_unlimited_exclusive"
    t.check_constraint "cost_budget IS NULL OR cost_budget > 0", name: "task_budgets_cost_positive"
    t.check_constraint "runs_budget IS NULL OR runs_budget > 0", name: "task_budgets_runs_positive"
    t.check_constraint "time_budget IS NULL OR time_budget > 0", name: "task_budgets_time_positive"
    t.check_constraint "tokens_budget IS NULL OR tokens_budget > 0", name: "task_budgets_tokens_positive"
  end

  create_table "task_comment_mentions", force: :cascade do |t|
    t.bigint "task_comment_id", null: false
    t.bigint "user_id"
    t.bigint "project_team_id"
    t.datetime "resolved_at"
    t.bigint "resolved_by_id"
    t.string "resolved_by_agent"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["project_team_id"], name: "index_task_comment_mentions_on_project_team_id"
    t.index ["resolved_by_id"], name: "index_task_comment_mentions_on_resolved_by_id"
    t.index ["task_comment_id", "project_team_id"], name: "index_task_comment_mentions_on_comment_and_team", unique: true, where: "(project_team_id IS NOT NULL)"
    t.index ["task_comment_id", "user_id"], name: "index_task_comment_mentions_on_comment_and_user", unique: true, where: "(user_id IS NOT NULL)"
    t.index ["task_comment_id"], name: "index_task_comment_mentions_on_task_comment_id"
    t.index ["user_id"], name: "index_task_comment_mentions_on_user_id"
    t.check_constraint "num_nonnulls(user_id, project_team_id) = 1", name: "task_comment_mentions_one_target"
  end

  create_table "task_comments", force: :cascade do |t|
    t.bigint "author_id"
    t.string "author_type", default: "human", null: false
    t.bigint "board_task_id", null: false
    t.text "body", null: false
    t.datetime "created_at", null: false
    t.string "tags", default: [], array: true
    t.bigint "parent_id"
    t.index ["author_id"], name: "index_task_comments_on_author_id"
    t.index ["board_task_id"], name: "index_task_comments_on_board_task_id"
    t.index ["parent_id"], name: "index_task_comments_on_parent_id"
  end

  create_table "template_installs", force: :cascade do |t|
    t.string "commit_sha", null: false
    t.datetime "created_at", null: false
    t.string "idempotency_key", null: false
    t.bigint "installed_by_id"
    t.string "namespace", null: false
    t.string "package_digest", null: false
    t.bigint "project_id", null: false
    t.string "slug", null: false
    t.datetime "updated_at", null: false
    t.integer "version", null: false
    t.index ["installed_by_id", "idempotency_key"], name: "index_template_installs_on_installed_by_id_and_idempotency_key", unique: true
    t.index ["installed_by_id"], name: "index_template_installs_on_installed_by_id"
    t.index ["namespace", "slug"], name: "index_template_installs_on_namespace_and_slug"
    t.index ["project_id"], name: "index_template_installs_on_project_id"
  end

  create_table "template_setup_items", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.jsonb "detail", default: {}, null: false
    t.string "kind", null: false
    t.integer "position", default: 0, null: false
    t.string "ref", null: false
    t.string "status", default: "pending", null: false
    t.bigint "template_install_id", null: false
    t.datetime "updated_at", null: false
    t.index ["template_install_id", "ref"], name: "index_template_setup_items_on_template_install_id_and_ref", unique: true
    t.index ["template_install_id"], name: "index_template_setup_items_on_template_install_id"
  end

  create_table "terminal_sessions", force: :cascade do |t|
    t.string "agent_type"
    t.string "artifacts_path"
    t.boolean "artifacts_reviewed", default: false
    t.bigint "cache_read_tokens", default: 0, null: false
    t.bigint "cache_write_tokens", default: 0, null: false
    t.datetime "collected_at"
    t.bigint "company_id", null: false
    t.bigint "configured_agent_id"
    t.string "container_id"
    t.jsonb "context_metadata"
    t.bigint "cost_cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.text "error_message"
    t.datetime "finished_at"
    t.datetime "finishing_at"
    t.text "initial_prompt"
    t.bigint "input_tokens", default: 0, null: false
    t.string "mcp_key"
    t.jsonb "metadata", default: {}
    t.string "mode", default: "interactive"
    t.string "models", default: [], null: false, array: true
    t.bigint "output_tokens", default: 0, null: false
    t.bigint "project_id"
    t.datetime "queued_at"
    t.datetime "ready_at"
    t.string "reasoning_effort"
    t.string "requested_model"
    t.string "route_token"
    t.jsonb "session_config", default: {}, null: false
    t.string "session_type", null: false
    t.datetime "started_at"
    t.string "state", null: false
    t.string "temporal_run_id"
    t.string "temporal_workflow_id"
    t.bigint "total_tokens", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.jsonb "version_ids", default: {}, null: false
    t.bigint "runner_id"
    t.bigint "runner_environment_id"
    t.bigint "restored_from_session_id"
    t.datetime "suspended_at"
    t.datetime "restore_expires_at"
    t.datetime "purge_requested_at"
    t.string "interface", default: "terminal", null: false
    t.jsonb "mcp_tool_limits", default: {}, null: false
    t.index ["company_id"], name: "index_terminal_sessions_on_company_id"
    t.index ["configured_agent_id"], name: "index_terminal_sessions_on_configured_agent_id"
    t.index ["finished_at"], name: "index_terminal_sessions_on_finished_at"
    t.index ["id", "company_id"], name: "index_terminal_sessions_on_id_and_company_id", unique: true
    t.index ["mcp_key"], name: "index_terminal_sessions_on_mcp_key", unique: true
    t.index ["project_id"], name: "index_terminal_sessions_on_project_id"
    t.index ["purge_requested_at"], name: "index_terminal_sessions_on_purge_requested_at", where: "(purge_requested_at IS NOT NULL)"
    t.index ["restore_expires_at"], name: "index_terminal_sessions_on_restore_expires_at", where: "(restore_expires_at IS NOT NULL)"
    t.index ["restored_from_session_id"], name: "index_terminal_sessions_on_restored_from_session_id"
    t.index ["route_token"], name: "index_terminal_sessions_on_route_token", unique: true
    t.index ["runner_environment_id"], name: "index_terminal_sessions_on_runner_environment_id"
    t.index ["runner_id"], name: "index_terminal_sessions_on_runner_id"
    t.index ["session_type"], name: "index_terminal_sessions_on_session_type"
    t.index ["state"], name: "index_terminal_sessions_on_state"
    t.index ["temporal_workflow_id"], name: "index_terminal_sessions_on_temporal_workflow_id"
    t.index ["user_id", "created_at"], name: "index_terminal_sessions_on_user_id_and_created_at"
    t.index ["user_id", "session_type"], name: "index_terminal_sessions_on_user_id_and_session_type"
    t.index ["user_id", "state"], name: "index_terminal_sessions_on_user_id_and_state"
    t.index ["user_id"], name: "index_terminal_sessions_on_user_id"
  end

  create_table "tool_files", force: :cascade do |t|
    t.text "content"
    t.datetime "created_at", null: false
    t.text "file_data"
    t.string "path", null: false
    t.bigint "tool_id", null: false
    t.datetime "updated_at", null: false
    t.index ["tool_id", "path"], name: "index_tool_files_on_tool_id_and_path", unique: true
    t.index ["tool_id"], name: "index_tool_files_on_tool_id"
  end

  create_table "tool_results", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.integer "duration_ms"
    t.string "error"
    t.string "execution_id", null: false
    t.integer "exit_code"
    t.text "output_data"
    t.text "result_data_data"
    t.string "state", default: "processing", null: false
    t.text "stderr_data"
    t.text "stdout_data"
    t.bigint "step_run_id"
    t.bigint "terminal_session_id"
    t.bigint "tool_id", null: false
    t.datetime "updated_at", null: false
    t.index ["execution_id"], name: "index_tool_results_on_execution_id", unique: true
    t.index ["state", "created_at"], name: "index_tool_results_on_state_and_created_at"
    t.index ["step_run_id"], name: "index_tool_results_on_step_run_id"
    t.index ["terminal_session_id"], name: "index_tool_results_on_terminal_session_id"
    t.index ["tool_id"], name: "index_tool_results_on_tool_id"
  end

  create_table "tools", force: :cascade do |t|
    t.text "command"
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.integer "current_version_number", default: 0, null: false
    t.string "definition_digest"
    t.datetime "deleted_at"
    t.text "description"
    t.string "display_name", null: false
    t.string "docker_image"
    t.string "docker_image_digest"
    t.boolean "enabled", default: true
    t.string "execution_mode", default: "container", null: false
    t.jsonb "input_schema", default: {}
    t.string "name", null: false
    t.bigint "project_id"
    t.jsonb "required_config_items", default: []
    t.string "requires_integration"
    t.bigint "scope_id"
    t.string "scope_type"
    t.string "source", default: "db", null: false
    t.jsonb "tags", default: [], null: false
    t.datetime "updated_at", null: false
    t.boolean "user_attachable", default: true, null: false
    t.string "files_digest"
    t.index ["company_id"], name: "index_tools_on_company_id"
    t.index ["deleted_at"], name: "index_tools_on_deleted_at"
    t.index ["name"], name: "index_tools_on_name_where_source_code", unique: true, where: "(((source)::text = 'code'::text) AND (deleted_at IS NULL))"
    t.index ["project_id"], name: "index_tools_on_project_id"
    t.index ["scope_type", "scope_id", "name"], name: "index_tools_on_scope_type_and_scope_id_and_name", unique: true, where: "(deleted_at IS NULL)"
  end

  add_check_constraint "tools", "name::text !~~ 'mcp\\_\\_%'::text", name: "tools_name_not_managed_namespace", validate: false
  add_check_constraint "tools", "project_id IS NULL AND company_id IS NULL OR scope_type IS NULL AND scope_id IS NULL AND project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL", name: "tools_tenant_columns", validate: false

  create_table "tracker_accounts", force: :cascade do |t|
    t.string "account_id", null: false
    t.datetime "closed_at"
    t.datetime "created_at", null: false
    t.datetime "first_seen_at", null: false
    t.datetime "last_seen_at", null: false
    t.string "provider", null: false
    t.datetime "reported_at"
    t.string "status", default: "active", null: false
    t.datetime "updated_at", null: false
    t.index ["provider", "account_id"], name: "index_tracker_accounts_on_provider_and_account_id", unique: true
    t.index ["provider", "status", "reported_at"], name: "index_tracker_accounts_on_provider_and_status_and_reported_at"
  end

  create_table "tracker_attachments", force: :cascade do |t|
    t.bigint "project_id", null: false
    t.string "provider", null: false
    t.string "instance", null: false
    t.string "issue_id", null: false
    t.string "external_id", null: false
    t.string "direction", null: false
    t.string "content_sha256", null: false
    t.bigint "task_asset_id"
    t.bigint "tracker_operation_id"
    t.jsonb "data", default: {}, null: false
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["project_id", "provider", "instance", "issue_id", "content_sha256"], name: "idx_tracker_attachments_content"
    t.index ["project_id", "provider", "instance", "issue_id", "external_id"], name: "idx_tracker_attachments_identity", unique: true
    t.index ["task_asset_id"], name: "index_tracker_attachments_on_task_asset_id"
  end

  create_table "tracker_deliveries", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "dedup_key", null: false
    t.jsonb "detail", default: {}, null: false
    t.jsonb "notifications", default: [], null: false
    t.string "status", default: "received", null: false
    t.bigint "tracker_subscription_id", null: false
    t.datetime "updated_at", null: false
    t.index ["created_at"], name: "index_tracker_deliveries_on_created_at"
    t.index ["tracker_subscription_id", "dedup_key"], name: "idx_tracker_deliveries_dedup", unique: true
  end

  create_table "tracker_operations", force: :cascade do |t|
    t.jsonb "chain", default: [], null: false
    t.jsonb "change", default: {}, null: false
    t.datetime "created_at", null: false
    t.string "error_code"
    t.string "issue_id"
    t.string "operation", null: false
    t.string "operation_key", null: false
    t.bigint "project_tracker_id", null: false
    t.string "request_digest", null: false
    t.jsonb "result", default: {}, null: false
    t.string "result_ref"
    t.string "state", default: "pending", null: false
    t.bigint "terminal_session_id"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.bigint "workflow_id"
    t.bigint "workflow_run_id"
    t.index ["project_tracker_id", "issue_id", "created_at"], name: "idx_tracker_operations_issue"
    t.index ["project_tracker_id", "operation_key"], name: "idx_tracker_operations_key", unique: true
  end

  create_table "tracker_subscriptions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.text "encrypted_secret"
    t.string "endpoint_token", null: false
    t.datetime "expires_at"
    t.string "external_scope_id"
    t.bigint "integration_id", null: false
    t.string "last_error"
    t.datetime "last_event_at"
    t.string "provider_subscription_id"
    t.jsonb "settings", default: {}, null: false
    t.string "status", default: "pending", null: false
    t.string "strategy", null: false
    t.datetime "updated_at", null: false
    t.index ["endpoint_token"], name: "index_tracker_subscriptions_on_endpoint_token", unique: true
    t.index ["expires_at"], name: "index_tracker_subscriptions_on_expires_at"
    t.index ["integration_id", "external_scope_id"], name: "idx_tracker_subscriptions_scope", unique: true, nulls_not_distinct: true
    t.index ["provider_subscription_id"], name: "index_tracker_subscriptions_on_provider_subscription_id"
  end

  create_table "trigger_bindings", force: :cascade do |t|
    t.string "aixle_changes", default: "ignore", null: false
    t.integer "cooldown_seconds", default: 0, null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.boolean "enabled", default: true, null: false
    t.string "event_type", null: false
    t.jsonb "filter_predicate", default: {}, null: false
    t.string "name"
    t.bigint "project_id", null: false
    t.bigint "project_tracker_id"
    t.jsonb "schedule_config", default: {}, null: false
    t.string "status_reporting", default: "failures", null: false
    t.bigint "subject_column_id"
    t.string "subject_policy", default: "none", null: false
    t.string "subject_title_template"
    t.string "trigger_mode", default: "auto", null: false
    t.datetime "updated_at", null: false
    t.bigint "workflow_id", null: false
    t.boolean "copy_attachments", default: false, null: false
    t.bigint "chat_conversation_id"
    t.bigint "run_as_team_id"
    t.bigint "repository_id"
    t.string "clickable_by", default: "project_members", null: false
    t.boolean "lock_buttons", default: true, null: false
    t.bigint "email_inbox_id"
    t.index ["chat_conversation_id"], name: "index_trigger_bindings_on_chat_conversation_id"
    t.index ["created_by_id"], name: "index_trigger_bindings_on_created_by_id"
    t.index ["email_inbox_id"], name: "index_trigger_bindings_on_email_inbox_id"
    t.index ["project_id", "event_type", "enabled"], name: "idx_on_project_id_event_type_enabled_44a9c97a71"
    t.index ["project_id"], name: "index_trigger_bindings_on_project_id"
    t.index ["project_tracker_id"], name: "index_trigger_bindings_on_project_tracker_id"
    t.index ["repository_id"], name: "index_trigger_bindings_on_repository_id"
    t.index ["run_as_team_id"], name: "index_trigger_bindings_on_run_as_team_id"
    t.index ["subject_column_id"], name: "index_trigger_bindings_on_subject_column_id"
    t.index ["workflow_id"], name: "index_trigger_bindings_on_workflow_id"
  end

  create_table "trigger_dispatches", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "dedup_key", null: false
    t.jsonb "detail", default: {}, null: false
    t.string "source"
    t.string "status", default: "matched", null: false
    t.bigint "trigger_binding_id"
    t.bigint "trigger_event_id", null: false
    t.datetime "updated_at", null: false
    t.bigint "workflow_run_id"
    t.index ["dedup_key"], name: "index_trigger_dispatches_on_dedup_key", unique: true
    t.index ["trigger_binding_id", "created_at"], name: "index_trigger_dispatches_on_binding_and_created_at"
    t.index ["trigger_binding_id"], name: "index_trigger_dispatches_on_trigger_binding_id"
    t.index ["trigger_event_id"], name: "index_trigger_dispatches_on_trigger_event_id"
    t.index ["workflow_run_id"], name: "index_trigger_dispatches_on_workflow_run_id"
  end

  create_table "trigger_events", force: :cascade do |t|
    t.bigint "actor_id"
    t.bigint "board_task_id"
    t.bigint "company_id"
    t.datetime "created_at", null: false
    t.jsonb "data", default: {}, null: false
    t.string "dedup_key"
    t.datetime "dispatched_at"
    t.string "event_type", null: false
    t.datetime "next_attempt_at"
    t.datetime "occurred_at"
    t.bigint "project_id"
    t.integer "relay_attempts", default: 0, null: false
    t.datetime "relay_claimed_at"
    t.string "relay_error"
    t.string "relay_state", default: "dispatched", null: false
    t.string "source"
    t.string "subject"
    t.datetime "updated_at", null: false
    t.index ["actor_id"], name: "index_trigger_events_on_actor_id"
    t.index ["board_task_id"], name: "index_trigger_events_on_board_task_id"
    t.index ["company_id", "event_type"], name: "index_trigger_events_on_company_id_and_event_type"
    t.index ["dedup_key"], name: "index_trigger_events_on_dedup_key_unique", unique: true, where: "(dedup_key IS NOT NULL)"
    t.index ["event_type"], name: "index_trigger_events_on_event_type"
    t.index ["project_id", "event_type"], name: "index_trigger_events_on_project_id_and_event_type"
    t.index ["relay_state", "created_at"], name: "index_trigger_events_pending_relay", where: "((relay_state)::text = ANY (ARRAY[('pending'::character varying)::text, ('dispatching'::character varying)::text]))"
  end

  create_table "usage_statistics", force: :cascade do |t|
    t.bigint "cache_read_tokens", default: 0, null: false
    t.bigint "cache_write_tokens", default: 0, null: false
    t.bigint "cost_cents", default: 0, null: false
    t.datetime "created_at", null: false
    t.integer "events_count", default: 0, null: false
    t.jsonb "events_data", default: []
    t.bigint "input_tokens", default: 0, null: false
    t.string "models", default: [], null: false, array: true
    t.bigint "output_tokens", default: 0, null: false
    t.string "source", default: "unknown", null: false
    t.bigint "terminal_session_id", null: false
    t.decimal "total_cents_precise", precision: 12, scale: 6, default: "0.0"
    t.datetime "updated_at", null: false
    t.index ["terminal_session_id"], name: "index_usage_statistics_on_terminal_session_id", unique: true
  end

  create_table "user_identities", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "email"
    t.boolean "email_verified", default: false, null: false
    t.bigint "identity_provider_id", null: false
    t.datetime "last_used_at"
    t.string "subject", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["identity_provider_id", "subject"], name: "index_user_identities_on_identity_provider_id_and_subject", unique: true
    t.index ["identity_provider_id"], name: "index_user_identities_on_identity_provider_id"
    t.index ["user_id"], name: "index_user_identities_on_user_id"
  end

  create_table "user_session_proofs", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "identity_provider_id", null: false
    t.datetime "proved_at", null: false
    t.datetime "updated_at", null: false
    t.bigint "user_session_id", null: false
    t.index ["identity_provider_id"], name: "index_user_session_proofs_on_identity_provider_id"
    t.index ["user_session_id", "identity_provider_id"], name: "index_user_session_proofs_unique_pair", unique: true
    t.index ["user_session_id"], name: "index_user_session_proofs_on_user_session_id"
  end

  create_table "user_sessions", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.bigint "impersonator_id"
    t.string "ip_address"
    t.datetime "last_seen_at", null: false
    t.datetime "revoked_at"
    t.datetime "updated_at", null: false
    t.string "user_agent"
    t.bigint "user_id", null: false
    t.index ["impersonator_id"], name: "index_user_sessions_on_impersonator_id"
    t.index ["user_id", "revoked_at"], name: "index_user_sessions_on_user_id_and_revoked_at"
    t.index ["user_id"], name: "index_user_sessions_on_user_id"
  end

  create_table "user_token_issuances", force: :cascade do |t|
    t.bigint "terminal_session_id", null: false
    t.bigint "company_id", null: false
    t.bigint "project_id", null: false
    t.bigint "acting_for_user_id", null: false
    t.bigint "session_user_id"
    t.string "tool_name", null: false
    t.string "provider", null: false
    t.bigint "oauth_credential_id"
    t.text "encrypted_token", null: false
    t.string "token_last_eight"
    t.string "target_login", null: false
    t.string "repository_full_names", default: [], null: false, array: true
    t.datetime "expires_at"
    t.datetime "created_at", null: false
    t.string "scopes", array: true
    t.index ["acting_for_user_id", "created_at"], name: "index_user_token_issuances_on_user_and_created_at"
    t.index ["acting_for_user_id"], name: "index_user_token_issuances_on_acting_for_user_id"
    t.index ["company_id"], name: "index_user_token_issuances_on_company_id"
    t.index ["oauth_credential_id"], name: "index_user_token_issuances_on_oauth_credential_id"
    t.index ["project_id"], name: "index_user_token_issuances_on_project_id"
    t.index ["session_user_id"], name: "index_user_token_issuances_on_session_user_id"
    t.index ["terminal_session_id"], name: "index_user_token_issuances_on_terminal_session_id"
  end

  create_table "users", force: :cascade do |t|
    t.string "avatar_url"
    t.datetime "created_at", null: false
    t.datetime "deleted_at"
    t.citext "email", null: false
    t.text "encrypted_totp_secret"
    t.bigint "last_company_id"
    t.jsonb "mcp_enabled_tools"
    t.string "mcp_token_digest"
    t.datetime "mcp_token_last_used_at"
    t.bigint "mcp_token_proof_provider_ids", array: true
    t.string "name", null: false
    t.string "password_digest"
    t.string "provider"
    t.datetime "sessions_revoked_at"
    t.boolean "share_active_sessions", default: false, null: false
    t.boolean "share_completed_sessions", default: true, null: false
    t.string "state", null: false
    t.boolean "super_admin", default: false, null: false
    t.datetime "totp_confirmed_at"
    t.string "uid"
    t.datetime "updated_at", null: false
    t.datetime "password_changed_at"
    t.boolean "exclude_from_teams", default: false, null: false
    t.boolean "dashboard_viewer", default: false, null: false
    t.boolean "inbox_digest", default: false, null: false
    t.datetime "inbox_digest_sent_at"
    t.string "session_view"
    t.index ["deleted_at"], name: "index_users_on_deleted_at", where: "(deleted_at IS NOT NULL)"
    t.index ["email"], name: "index_users_on_email", unique: true
    t.index ["mcp_token_digest"], name: "index_users_on_mcp_token_digest", unique: true
    t.index ["provider", "uid"], name: "index_users_on_provider_and_uid", unique: true
    t.index ["state"], name: "index_users_on_state"
  end

  create_table "webauthn_credentials", force: :cascade do |t|
    t.datetime "created_at", null: false
    t.string "external_id", null: false
    t.datetime "last_used_at"
    t.string "nickname"
    t.string "public_key", null: false
    t.bigint "sign_count", default: 0, null: false
    t.datetime "updated_at", null: false
    t.bigint "user_id", null: false
    t.index ["external_id"], name: "index_webauthn_credentials_on_external_id", unique: true
    t.index ["user_id"], name: "index_webauthn_credentials_on_user_id"
  end

  create_table "webhook_endpoints", force: :cascade do |t|
    t.bigint "company_id"
    t.jsonb "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.bigint "created_by_id"
    t.boolean "enabled", default: true, null: false
    t.text "encrypted_secret"
    t.bigint "project_id"
    t.string "provider", default: "generic", null: false
    t.string "slug", null: false
    t.datetime "updated_at", null: false
    t.string "verification_strategy", default: "none", null: false
    t.index ["company_id"], name: "index_webhook_endpoints_on_company_id"
    t.index ["created_by_id"], name: "index_webhook_endpoints_on_created_by_id"
    t.index ["project_id"], name: "index_webhook_endpoints_on_project_id"
    t.index ["slug"], name: "index_webhook_endpoints_on_slug", unique: true
  end

  create_table "workflow_resource_links", force: :cascade do |t|
    t.bigint "workflow_id", null: false
    t.bigint "tool_id"
    t.bigint "skill_id"
    t.bigint "mcp_server_id"
    t.bigint "asset_id"
    t.bigint "repository_id"
    t.bigint "config_item_id"
    t.integer "position", null: false
    t.bigint "aws_oidc_role_id"
    t.bigint "integration_id"
    t.bigint "project_tracker_id"
    t.bigint "google_role_id"
    t.bigint "azure_role_id"
    t.bigint "page_id"
    t.string "page_access"
    t.jsonb "mcp_allowed_tools"
    t.index ["asset_id"], name: "index_workflow_resource_links_on_asset_id", where: "(asset_id IS NOT NULL)"
    t.index ["aws_oidc_role_id"], name: "index_workflow_resource_links_on_aws_oidc_role_id", where: "(aws_oidc_role_id IS NOT NULL)"
    t.index ["azure_role_id"], name: "index_workflow_resource_links_on_azure_role_id", where: "(azure_role_id IS NOT NULL)"
    t.index ["config_item_id"], name: "index_workflow_resource_links_on_config_item_id", where: "(config_item_id IS NOT NULL)"
    t.index ["google_role_id"], name: "index_workflow_resource_links_on_google_role_id", where: "(google_role_id IS NOT NULL)"
    t.index ["integration_id"], name: "index_workflow_resource_links_on_integration_id", where: "(integration_id IS NOT NULL)"
    t.index ["mcp_server_id"], name: "index_workflow_resource_links_on_mcp_server_id", where: "(mcp_server_id IS NOT NULL)"
    t.index ["page_id"], name: "index_workflow_resource_links_on_page_id", where: "(page_id IS NOT NULL)"
    t.index ["project_tracker_id"], name: "index_workflow_resource_links_on_project_tracker_id", where: "(project_tracker_id IS NOT NULL)"
    t.index ["repository_id"], name: "index_workflow_resource_links_on_repository_id", where: "(repository_id IS NOT NULL)"
    t.index ["skill_id"], name: "index_workflow_resource_links_on_skill_id", where: "(skill_id IS NOT NULL)"
    t.index ["tool_id"], name: "index_workflow_resource_links_on_tool_id", where: "(tool_id IS NOT NULL)"
    t.index ["workflow_id", "asset_id"], name: "index_workflow_resource_links_on_workflow_id_and_asset_id", unique: true, where: "(asset_id IS NOT NULL)"
    t.index ["workflow_id", "aws_oidc_role_id"], name: "idx_on_workflow_id_aws_oidc_role_id_959f9c144b", unique: true, where: "(aws_oidc_role_id IS NOT NULL)"
    t.index ["workflow_id", "azure_role_id"], name: "index_workflow_resource_links_on_workflow_id_and_azure_role_id", unique: true, where: "(azure_role_id IS NOT NULL)"
    t.index ["workflow_id", "config_item_id"], name: "idx_on_workflow_id_config_item_id_44574998dd", unique: true, where: "(config_item_id IS NOT NULL)"
    t.index ["workflow_id", "google_role_id"], name: "idx_on_workflow_id_google_role_id_cde42caf40", unique: true, where: "(google_role_id IS NOT NULL)"
    t.index ["workflow_id", "integration_id"], name: "idx_on_workflow_id_integration_id_e8fbb99549", unique: true, where: "(integration_id IS NOT NULL)"
    t.index ["workflow_id", "mcp_server_id"], name: "index_workflow_resource_links_on_workflow_id_and_mcp_server_id", unique: true, where: "(mcp_server_id IS NOT NULL)"
    t.index ["workflow_id", "page_id"], name: "index_workflow_resource_links_on_workflow_id_and_page_id", unique: true, where: "(page_id IS NOT NULL)"
    t.index ["workflow_id", "project_tracker_id"], name: "idx_on_workflow_id_project_tracker_id_e1f639b897", unique: true, where: "(project_tracker_id IS NOT NULL)"
    t.index ["workflow_id", "repository_id"], name: "index_workflow_resource_links_on_workflow_id_and_repository_id", unique: true, where: "(repository_id IS NOT NULL)"
    t.index ["workflow_id", "skill_id"], name: "index_workflow_resource_links_on_workflow_id_and_skill_id", unique: true, where: "(skill_id IS NOT NULL)"
    t.index ["workflow_id", "tool_id"], name: "index_workflow_resource_links_on_workflow_id_and_tool_id", unique: true, where: "(tool_id IS NOT NULL)"
    t.index ["workflow_id"], name: "index_workflow_resource_links_on_workflow_id"
    t.check_constraint "num_nonnulls(tool_id, skill_id, mcp_server_id, asset_id, repository_id, config_item_id, aws_oidc_role_id, integration_id, project_tracker_id, google_role_id, azure_role_id, page_id) = 1", name: "workflow_resource_links_one_resource"
  end

  create_table "workflow_run_assets", force: :cascade do |t|
    t.string "content_type"
    t.datetime "created_at", null: false
    t.jsonb "file_data"
    t.integer "file_size"
    t.string "name", null: false
    t.bigint "produced_by_step_run_id"
    t.string "public_token"
    t.string "s3_key"
    t.datetime "shared_at"
    t.bigint "shared_by_id"
    t.bigint "shared_in_session_id"
    t.datetime "updated_at", null: false
    t.bigint "workflow_run_id", null: false
    t.index ["produced_by_step_run_id"], name: "index_workflow_run_assets_on_produced_by_step_run_id"
    t.index ["public_token"], name: "index_workflow_run_assets_on_public_token", unique: true, where: "(public_token IS NOT NULL)"
    t.index ["shared_by_id"], name: "index_workflow_run_assets_on_shared_by_id", where: "(shared_by_id IS NOT NULL)"
    t.index ["shared_in_session_id"], name: "index_workflow_run_assets_on_shared_in_session_id", where: "(shared_in_session_id IS NOT NULL)"
    t.index ["workflow_run_id"], name: "index_workflow_run_assets_on_workflow_run_id"
  end

  create_table "workflow_runs", force: :cascade do |t|
    t.string "agent_runtime"
    t.bigint "board_task_id"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "execution_started_at"
    t.bigint "failed_agent_credential_id"
    t.string "failure_reason"
    t.string "idempotency_key"
    t.jsonb "input_asset_ids", default: []
    t.string "mode", default: "interactive", null: false
    t.bigint "project_id", null: false
    t.integer "relay_attempts", default: 0, null: false
    t.datetime "relay_claimed_at"
    t.string "relay_error"
    t.string "relay_state", default: "dispatched", null: false
    t.jsonb "repository_ids", default: [], null: false
    t.bigint "retried_from_run_id"
    t.jsonb "shared_context", default: {}
    t.string "source"
    t.datetime "started_at"
    t.string "state", default: "pending", null: false
    t.jsonb "step_overrides", default: {}, null: false
    t.integer "step_runs_count", default: 0, null: false
    t.datetime "stop_requested_at"
    t.datetime "updated_at", null: false
    t.bigint "user_id"
    t.bigint "workflow_id", null: false
    t.bigint "runner_id"
    t.bigint "team_id"
    t.index ["board_task_id"], name: "index_workflow_runs_on_board_task_id"
    t.index ["failed_agent_credential_id"], name: "index_workflow_runs_on_failed_agent_credential_id"
    t.index ["project_id"], name: "index_workflow_runs_on_project_id"
    t.index ["relay_state", "created_at"], name: "index_workflow_runs_pending_relay", where: "((relay_state)::text = 'pending'::text)"
    t.index ["retried_from_run_id"], name: "index_workflow_runs_on_retried_from_run_id"
    t.index ["runner_id"], name: "index_workflow_runs_on_runner_id"
    t.index ["state"], name: "index_workflow_runs_on_state"
    t.index ["team_id"], name: "index_workflow_runs_on_team_id"
    t.index ["user_id", "created_at"], name: "index_workflow_runs_on_user_id_and_created_at"
    t.index ["user_id", "idempotency_key"], name: "index_workflow_runs_on_user_id_and_idempotency_key", unique: true, where: "(idempotency_key IS NOT NULL)"
    t.index ["user_id"], name: "index_workflow_runs_on_user_id"
    t.index ["workflow_id", "state"], name: "index_workflow_runs_on_workflow_id_and_state"
    t.index ["workflow_id"], name: "index_workflow_runs_on_workflow_id"
  end

  create_table "workflows", force: :cascade do |t|
    t.bigint "company_id"
    t.jsonb "config", default: {}, null: false
    t.datetime "created_at", null: false
    t.integer "current_version_number", default: 0, null: false
    t.datetime "deleted_at"
    t.text "description"
    t.string "name", null: false
    t.bigint "project_id"
    t.datetime "published_at"
    t.bigint "published_by_id"
    t.bigint "scope_id", null: false
    t.string "scope_type", null: false
    t.datetime "updated_at", null: false
    t.bigint "runner_id"
    t.bigint "draft_of_id"
    t.integer "draft_base_version"
    t.index ["company_id"], name: "index_workflows_on_company_id"
    t.index ["deleted_at"], name: "index_workflows_on_deleted_at"
    t.index ["draft_of_id"], name: "index_workflows_on_draft_of_id", where: "(draft_of_id IS NOT NULL)"
    t.index ["draft_of_id"], name: "index_workflows_on_open_draft", unique: true, where: "((draft_of_id IS NOT NULL) AND (deleted_at IS NULL))"
    t.index ["project_id"], name: "index_workflows_on_project_id"
    t.index ["published_at"], name: "index_workflows_on_published_at", where: "(published_at IS NOT NULL)"
    t.index ["published_by_id"], name: "index_workflows_on_published_by_id"
    t.index ["runner_id"], name: "index_workflows_on_runner_id"
    t.index ["scope_type", "scope_id", "name"], name: "index_workflows_on_scope_and_name_unique", unique: true, where: "((deleted_at IS NULL) AND (draft_of_id IS NULL))"
    t.index ["scope_type", "scope_id"], name: "index_workflows_on_scope_type_and_scope_id"
    t.index ["scope_type"], name: "index_workflows_on_system_scope", where: "((scope_type)::text = 'System'::text)"
  end

  add_check_constraint "workflows", "project_id IS NULL AND company_id IS NULL OR scope_type::text = 'System'::text AND project_id IS NULL AND company_id IS NULL OR scope_type::text = 'Project'::text AND project_id = scope_id AND company_id IS NOT NULL", name: "workflows_tenant_columns", validate: false

  create_table "youtrack_pairings", force: :cascade do |t|
    t.string "public_id", null: false
    t.string "secret_digest", null: false
    t.string "code", null: false
    t.string "origin", null: false
    t.string "status", default: "pending", null: false
    t.string "instance_url", null: false
    t.bigint "company_id"
    t.bigint "project_id"
    t.bigint "user_id"
    t.bigint "integration_id"
    t.datetime "expires_at", null: false
    t.datetime "approved_at"
    t.datetime "completed_at"
    t.datetime "created_at", null: false
    t.datetime "updated_at", null: false
    t.index ["code"], name: "index_youtrack_pairings_on_code", unique: true, where: "((status)::text = 'pending'::text)"
    t.index ["company_id"], name: "index_youtrack_pairings_on_company_id"
    t.index ["integration_id"], name: "index_youtrack_pairings_on_integration_id"
    t.index ["project_id"], name: "index_youtrack_pairings_on_project_id"
    t.index ["public_id"], name: "index_youtrack_pairings_on_public_id", unique: true
    t.index ["user_id"], name: "index_youtrack_pairings_on_user_id"
  end

  add_foreign_key "act_as_consents", "companies", on_delete: :cascade
  add_foreign_key "act_as_consents", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_act_as_consents_project_company", on_delete: :cascade
  add_foreign_key "act_as_consents", "projects", on_delete: :cascade
  add_foreign_key "act_as_consents", "users", on_delete: :cascade
  add_foreign_key "agencies", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "agency_attachments", "agencies", on_delete: :cascade
  add_foreign_key "agency_attachments", "companies", on_delete: :cascade
  add_foreign_key "agency_attachments", "users", column: "approved_by_id", on_delete: :nullify
  add_foreign_key "agency_attachments", "users", column: "ended_by_id", on_delete: :nullify
  add_foreign_key "agency_client_assignments", "agency_memberships", on_delete: :cascade
  add_foreign_key "agency_client_assignments", "companies", on_delete: :cascade
  add_foreign_key "agency_client_requests", "agencies", on_delete: :cascade
  add_foreign_key "agency_client_requests", "companies", on_delete: :cascade
  add_foreign_key "agency_client_requests", "users", column: "answered_by_id", on_delete: :nullify
  add_foreign_key "agency_client_requests", "users", column: "approved_by_id", on_delete: :nullify
  add_foreign_key "agency_client_requests", "users", column: "requested_by_id", on_delete: :nullify
  add_foreign_key "agency_memberships", "agencies", on_delete: :cascade
  add_foreign_key "agency_memberships", "users", column: "invited_by_id", on_delete: :nullify
  add_foreign_key "agency_memberships", "users", on_delete: :cascade
  add_foreign_key "agency_own_workspaces", "agencies", on_delete: :cascade
  add_foreign_key "agency_own_workspaces", "companies", on_delete: :cascade
  add_foreign_key "agent_credentials", "agencies", on_delete: :cascade
  add_foreign_key "agent_credentials", "companies"
  add_foreign_key "agent_credentials", "users"
  add_foreign_key "agents", "companies", on_delete: :cascade, validate: false
  add_foreign_key "agents", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_agents_project_company", on_delete: :cascade, validate: false
  add_foreign_key "agents", "projects", on_delete: :cascade, validate: false
  add_foreign_key "asset_versions", "assets", on_delete: :cascade
  add_foreign_key "asset_versions", "users", column: "uploaded_by_id", on_delete: :nullify
  add_foreign_key "assets", "companies", on_delete: :cascade, validate: false
  add_foreign_key "assets", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_assets_project_company", on_delete: :cascade, validate: false
  add_foreign_key "assets", "projects", on_delete: :cascade, validate: false
  add_foreign_key "assets", "step_runs", on_delete: :nullify
  add_foreign_key "assets", "terminal_sessions", column: "shared_in_session_id", on_delete: :nullify
  add_foreign_key "assets", "terminal_sessions", on_delete: :nullify
  add_foreign_key "assets", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "assets", "users", column: "shared_by_id", on_delete: :nullify
  add_foreign_key "aws_oidc_credential_issuances", "aws_oidc_roles", on_delete: :nullify
  add_foreign_key "aws_oidc_credential_issuances", "projects", on_delete: :cascade
  add_foreign_key "aws_oidc_credential_issuances", "step_runs", on_delete: :nullify
  add_foreign_key "aws_oidc_credential_issuances", "terminal_sessions", on_delete: :cascade
  add_foreign_key "aws_oidc_credential_issuances", "users", on_delete: :nullify
  add_foreign_key "aws_oidc_roles", "integrations", on_delete: :cascade
  add_foreign_key "aws_oidc_roles", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "azure_credential_issuances", "azure_roles", on_delete: :nullify
  add_foreign_key "azure_credential_issuances", "projects", on_delete: :cascade
  add_foreign_key "azure_credential_issuances", "step_runs", on_delete: :nullify
  add_foreign_key "azure_credential_issuances", "terminal_sessions", on_delete: :cascade
  add_foreign_key "azure_credential_issuances", "users", on_delete: :nullify
  add_foreign_key "azure_devops_deliveries", "azure_devops_subscriptions"
  add_foreign_key "azure_devops_installations", "companies"
  add_foreign_key "azure_devops_installations", "users", column: "approved_by_id", on_delete: :nullify
  add_foreign_key "azure_devops_operations", "integrations", on_delete: :cascade
  add_foreign_key "azure_devops_subscriptions", "integrations", on_delete: :cascade
  add_foreign_key "azure_roles", "integrations", on_delete: :cascade
  add_foreign_key "azure_roles", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "billing_cancellations", "companies", on_delete: :cascade
  add_foreign_key "billing_cancellations", "users", on_delete: :nullify
  add_foreign_key "bitbucket_installations", "companies", on_delete: :nullify
  add_foreign_key "bitbucket_installations", "users", column: "bound_by_id", on_delete: :nullify
  add_foreign_key "bitbucket_pairings", "bitbucket_installations", on_delete: :cascade
  add_foreign_key "board_activities", "board_tasks", on_delete: :cascade
  add_foreign_key "board_activities", "projects", on_delete: :cascade
  add_foreign_key "board_activities", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "board_column_placements", "board_columns", column: ["board_column_id", "project_id"], primary_key: ["id", "project_id"], name: "fk_board_column_placements_column", on_delete: :cascade
  add_foreign_key "board_column_placements", "boards", column: ["board_id", "project_id"], primary_key: ["id", "project_id"], name: "fk_board_column_placements_board", on_delete: :cascade
  add_foreign_key "board_column_placements", "projects", on_delete: :cascade
  add_foreign_key "board_columns", "projects", on_delete: :cascade
  add_foreign_key "board_fields", "projects", on_delete: :cascade
  add_foreign_key "board_tasks", "board_columns", column: ["board_column_id", "project_id"], primary_key: ["id", "project_id"], name: "fk_board_tasks_column"
  add_foreign_key "board_tasks", "board_tasks", column: "parent_task_id", on_delete: :nullify
  add_foreign_key "board_tasks", "project_teams", column: "assignee_team_id", on_delete: :nullify
  add_foreign_key "board_tasks", "projects", on_delete: :cascade
  add_foreign_key "board_tasks", "users", column: "assignee_id", on_delete: :nullify
  add_foreign_key "board_tasks", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "board_view_presets", "projects", on_delete: :cascade
  add_foreign_key "board_view_presets", "users"
  add_foreign_key "board_visits", "boards", on_delete: :cascade
  add_foreign_key "board_visits", "users", on_delete: :cascade
  add_foreign_key "boards", "projects", on_delete: :cascade
  add_foreign_key "catalog_templates", "agencies", on_delete: :cascade
  add_foreign_key "catalog_templates", "companies", on_delete: :cascade
  add_foreign_key "catalog_templates", "projects", column: "source_project_id", on_delete: :nullify
  add_foreign_key "catalog_templates", "users", column: "published_by_id", on_delete: :nullify
  add_foreign_key "chat_channel_connections", "chat_conversations", on_delete: :cascade
  add_foreign_key "chat_channel_connections", "companies", on_delete: :cascade
  add_foreign_key "chat_channel_connections", "projects", on_delete: :cascade
  add_foreign_key "chat_channel_connections", "users", column: "requested_by_id", on_delete: :nullify
  add_foreign_key "chat_connect_codes", "chat_channel_connections", on_delete: :nullify
  add_foreign_key "chat_connect_codes", "companies", on_delete: :cascade
  add_foreign_key "chat_connect_codes", "integrations", on_delete: :cascade
  add_foreign_key "chat_connect_codes", "projects", on_delete: :cascade
  add_foreign_key "chat_connect_codes", "trigger_bindings", on_delete: :nullify
  add_foreign_key "chat_connect_codes", "users", column: "requested_by_id", on_delete: :nullify
  add_foreign_key "chat_conversations", "chat_workspaces", on_delete: :cascade
  add_foreign_key "chat_conversations", "integrations", on_delete: :nullify
  add_foreign_key "chat_identities", "users", on_delete: :cascade
  add_foreign_key "chat_messages", "chat_conversations", on_delete: :cascade
  add_foreign_key "chat_messages", "companies", on_delete: :cascade
  add_foreign_key "chat_messages", "projects", on_delete: :nullify
  add_foreign_key "chat_messages", "workflow_runs", on_delete: :nullify
  add_foreign_key "column_transitions", "board_columns", column: "from_column_id", on_delete: :nullify
  add_foreign_key "column_transitions", "board_columns", column: "to_column_id", on_delete: :nullify
  add_foreign_key "column_transitions", "board_tasks", on_delete: :cascade
  add_foreign_key "column_transitions", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "column_transitions", "workflow_runs", on_delete: :nullify
  add_foreign_key "column_workflow_bindings", "board_columns", on_delete: :cascade
  add_foreign_key "column_workflow_bindings", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "column_workflow_bindings", "workflows", on_delete: :cascade
  add_foreign_key "companies", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "company_auth_policies", "companies"
  add_foreign_key "company_auth_policies", "identity_providers"
  add_foreign_key "company_billing_state_changes", "companies", on_delete: :cascade
  add_foreign_key "company_capacity_changes", "companies", on_delete: :cascade
  add_foreign_key "company_capacity_usages", "companies", on_delete: :cascade
  add_foreign_key "company_memberships", "agencies"
  add_foreign_key "company_memberships", "companies"
  add_foreign_key "company_memberships", "users"
  add_foreign_key "company_memberships", "users", column: "invited_by_id", on_delete: :nullify
  add_foreign_key "company_usage_hours", "companies", on_delete: :cascade
  add_foreign_key "config_items", "companies", on_delete: :cascade, validate: false
  add_foreign_key "config_items", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_config_items_project_company", on_delete: :cascade, validate: false
  add_foreign_key "config_items", "projects", on_delete: :cascade, validate: false
  add_foreign_key "email_inboxes", "projects", on_delete: :cascade
  add_foreign_key "email_inboxes", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "email_messages", "board_tasks", on_delete: :nullify
  add_foreign_key "email_messages", "email_inboxes", on_delete: :cascade
  add_foreign_key "email_messages", "trigger_events", on_delete: :nullify
  add_foreign_key "email_messages", "workflow_runs", on_delete: :nullify
  add_foreign_key "entity_versions", "companies", on_delete: :cascade
  add_foreign_key "entity_versions", "entity_versions", column: "restored_from_id", on_delete: :nullify
  add_foreign_key "entity_versions", "projects", on_delete: :cascade
  add_foreign_key "entity_versions", "terminal_sessions", on_delete: :nullify
  add_foreign_key "entity_versions", "users", column: "author_id", on_delete: :nullify
  add_foreign_key "external_resources", "board_tasks", on_delete: :cascade
  add_foreign_key "feature_flag_overrides", "companies", on_delete: :cascade
  add_foreign_key "feature_flag_overrides", "feature_flags", on_delete: :cascade
  add_foreign_key "feature_flag_overrides", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "feature_flag_project_overrides", "feature_flags", on_delete: :cascade
  add_foreign_key "feature_flag_project_overrides", "projects", on_delete: :cascade
  add_foreign_key "feature_flag_project_overrides", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "feature_flags", "users", column: "updated_by_id", on_delete: :nullify
  add_foreign_key "feedback_attachments", "feedback_submissions", on_delete: :cascade
  add_foreign_key "feedback_submissions", "companies", on_delete: :cascade
  add_foreign_key "feedback_submissions", "users", on_delete: :nullify
  add_foreign_key "folders", "companies", on_delete: :cascade, validate: false
  add_foreign_key "folders", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_folders_project_company", on_delete: :cascade, validate: false
  add_foreign_key "folders", "projects", on_delete: :cascade, validate: false
  add_foreign_key "folders", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "gates", "board_columns", column: "on_fail_column_id", on_delete: :nullify
  add_foreign_key "gates", "board_columns", column: "on_pass_column_id", on_delete: :nullify
  add_foreign_key "gates", "board_tasks", on_delete: :cascade
  add_foreign_key "gates", "users", column: "creator_id", on_delete: :nullify
  add_foreign_key "google_credential_issuances", "google_roles", on_delete: :nullify
  add_foreign_key "google_credential_issuances", "projects", on_delete: :cascade
  add_foreign_key "google_credential_issuances", "step_runs", on_delete: :nullify
  add_foreign_key "google_credential_issuances", "terminal_sessions", on_delete: :cascade
  add_foreign_key "google_credential_issuances", "users", on_delete: :nullify
  add_foreign_key "google_roles", "integrations", on_delete: :cascade
  add_foreign_key "google_roles", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "identity_providers", "companies"
  add_foreign_key "insights_otlp_batches", "integrations", on_delete: :cascade
  add_foreign_key "insights_otlp_batches", "projects", on_delete: :cascade
  add_foreign_key "insights_otlp_batches", "terminal_sessions", on_delete: :cascade
  add_foreign_key "integration_data", "integrations", on_delete: :cascade
  add_foreign_key "integrations", "azure_devops_installations", on_delete: :restrict
  add_foreign_key "integrations", "bitbucket_installations", on_delete: :restrict
  add_foreign_key "integrations", "chat_workspaces", on_delete: :nullify
  add_foreign_key "integrations", "companies"
  add_foreign_key "integrations", "projects", on_delete: :cascade
  add_foreign_key "integrations", "users", column: "connected_by_id", on_delete: :nullify
  add_foreign_key "legal_acceptances", "companies", on_delete: :nullify
  add_foreign_key "legal_acceptances", "users", on_delete: :nullify
  add_foreign_key "magic_link_tokens", "users"
  add_foreign_key "marketplace_licenses", "companies"
  add_foreign_key "marketplace_licenses", "companies", column: "proposed_company_id", on_delete: :nullify
  add_foreign_key "marketplace_subscription_events", "marketplace_licenses"
  add_foreign_key "mcp_auth_grants", "users", on_delete: :cascade
  add_foreign_key "mcp_auth_tokens", "mcp_auth_grants", column: "grant_id", on_delete: :cascade
  add_foreign_key "mcp_servers", "companies", on_delete: :cascade, validate: false
  add_foreign_key "mcp_servers", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_mcp_servers_project_company", on_delete: :cascade, validate: false
  add_foreign_key "mcp_servers", "projects", on_delete: :cascade, validate: false
  add_foreign_key "notification_company_mutes", "companies", on_delete: :cascade
  add_foreign_key "notification_company_mutes", "users", on_delete: :cascade
  add_foreign_key "notification_preferences", "users", on_delete: :cascade
  add_foreign_key "notification_project_mutes", "projects", on_delete: :cascade
  add_foreign_key "notification_project_mutes", "users", on_delete: :cascade
  add_foreign_key "notifications", "companies", on_delete: :cascade
  add_foreign_key "notifications", "projects", on_delete: :cascade
  add_foreign_key "notifications", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "notifications", "users", on_delete: :cascade
  add_foreign_key "oauth_clients", "integrations", on_delete: :cascade
  add_foreign_key "oauth_clients", "mcp_servers", on_delete: :cascade
  add_foreign_key "oauth_credentials", "mcp_servers", on_delete: :cascade
  add_foreign_key "oauth_credentials", "oauth_clients"
  add_foreign_key "oauth_credentials", "users", column: "connected_by_id", on_delete: :nullify
  add_foreign_key "page_messages", "pages", on_delete: :cascade
  add_foreign_key "page_messages", "users", on_delete: :nullify
  add_foreign_key "page_review_submissions", "page_reviews", on_delete: :cascade
  add_foreign_key "page_review_submissions", "users", on_delete: :nullify
  add_foreign_key "page_reviews", "board_tasks", on_delete: :nullify
  add_foreign_key "page_reviews", "gates", on_delete: :nullify
  add_foreign_key "page_reviews", "pages", on_delete: :cascade
  add_foreign_key "page_reviews", "projects", on_delete: :cascade
  add_foreign_key "page_reviews", "step_runs", on_delete: :nullify
  add_foreign_key "page_reviews", "terminal_sessions", column: "session_id", on_delete: :nullify
  add_foreign_key "page_reviews", "users", column: "closed_by_id", on_delete: :nullify
  add_foreign_key "page_reviews", "users", column: "requested_by_id", on_delete: :nullify
  add_foreign_key "page_reviews", "workflow_runs", on_delete: :nullify
  add_foreign_key "page_versions", "pages", on_delete: :cascade
  add_foreign_key "page_versions", "terminal_sessions", column: "created_by_session_id", on_delete: :nullify
  add_foreign_key "pages", "board_tasks", on_delete: :nullify
  add_foreign_key "pages", "projects", on_delete: :cascade
  add_foreign_key "pages", "step_runs", column: "author_step_run_id", on_delete: :nullify
  add_foreign_key "pages", "steps", column: "setup_step_id", on_delete: :nullify
  add_foreign_key "pages", "terminal_sessions", column: "author_session_id", on_delete: :nullify
  add_foreign_key "pages", "terminal_sessions", column: "current_session_id", on_delete: :nullify
  add_foreign_key "pages", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "pages", "users", column: "owner_id", on_delete: :nullify
  add_foreign_key "pages", "workflow_runs", on_delete: :nullify
  add_foreign_key "project_collaborators", "projects", on_delete: :cascade
  add_foreign_key "project_collaborators", "users"
  add_foreign_key "project_favorites", "projects", on_delete: :cascade
  add_foreign_key "project_favorites", "users"
  add_foreign_key "project_team_members", "project_teams", on_delete: :cascade
  add_foreign_key "project_team_members", "users", column: "added_by_id", on_delete: :nullify
  add_foreign_key "project_team_members", "users", on_delete: :cascade
  add_foreign_key "project_teams", "projects", on_delete: :cascade
  add_foreign_key "project_teams", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "project_trackers", "integrations", on_delete: :cascade
  add_foreign_key "project_trackers", "projects", on_delete: :cascade
  add_foreign_key "projects", "companies"
  add_foreign_key "projects", "users", column: "owner_id"
  add_foreign_key "pull_request_operations", "integrations", on_delete: :cascade
  add_foreign_key "pull_request_operations", "repositories", on_delete: :cascade
  add_foreign_key "pull_request_operations", "users", column: "acting_user_id", on_delete: :nullify
  add_foreign_key "received_webhooks", "webhook_endpoints", on_delete: :cascade
  add_foreign_key "repositories", "companies", on_delete: :cascade, validate: false
  add_foreign_key "repositories", "integrations", column: ["integration_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_repositories_integration_company", validate: false
  add_foreign_key "repositories", "integrations", on_delete: :cascade
  add_foreign_key "repositories", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_repositories_project_company", on_delete: :cascade, validate: false
  add_foreign_key "repositories", "projects", on_delete: :cascade, validate: false
  add_foreign_key "runner_credentials", "companies", on_delete: :cascade
  add_foreign_key "runner_credentials", "runner_credentials", column: "rotated_from_id", on_delete: :nullify
  add_foreign_key "runner_credentials", "runner_environments", column: ["runner_environment_id", "runner_id"], primary_key: ["id", "runner_id"], name: "fk_runner_credentials_environment_runner", on_delete: :cascade
  add_foreign_key "runner_credentials", "runner_environments", on_delete: :cascade
  add_foreign_key "runner_credentials", "runners", column: ["runner_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_runner_credentials_runner_company", on_delete: :cascade
  add_foreign_key "runner_credentials", "runners", on_delete: :cascade
  add_foreign_key "runner_credentials", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "runner_environments", "companies", on_delete: :cascade
  add_foreign_key "runner_environments", "runners", column: ["runner_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_runner_environments_runner_company", on_delete: :cascade
  add_foreign_key "runner_environments", "runners", on_delete: :cascade
  add_foreign_key "runner_environments", "terminal_sessions", column: "current_session_id", on_delete: :nullify
  add_foreign_key "runner_environments", "terminal_sessions", column: ["current_session_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_runner_environments_current_session_company", deferrable: :deferred
  add_foreign_key "runner_environments", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "runner_operations", "companies", on_delete: :cascade
  add_foreign_key "runner_operations", "runner_environments", column: ["runner_environment_id", "runner_id"], primary_key: ["id", "runner_id"], name: "fk_runner_operations_environment_runner", on_delete: :cascade
  add_foreign_key "runner_operations", "runner_environments", on_delete: :cascade
  add_foreign_key "runner_operations", "runners", column: ["runner_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_runner_operations_runner_company", on_delete: :cascade
  add_foreign_key "runner_operations", "runners", on_delete: :cascade
  add_foreign_key "runner_operations", "terminal_sessions", column: ["terminal_session_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_runner_operations_session_company", on_delete: :cascade
  add_foreign_key "runner_operations", "terminal_sessions", on_delete: :cascade
  add_foreign_key "runners", "companies", on_delete: :cascade
  add_foreign_key "runners", "integrations"
  add_foreign_key "runners", "integrations", column: ["integration_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_runners_integration_company"
  add_foreign_key "runners", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_runners_project_company", on_delete: :cascade
  add_foreign_key "runners", "projects", on_delete: :cascade
  add_foreign_key "runners", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "scim_configurations", "companies"
  add_foreign_key "scim_configurations", "identity_providers"
  add_foreign_key "session_admissions", "session_admission_pools"
  add_foreign_key "session_admissions", "terminal_sessions"
  add_foreign_key "session_checkpoints", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_concurrency_limits", "companies", on_delete: :cascade, validate: false
  add_foreign_key "session_concurrency_limits", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_session_concurrency_limits_project_company", on_delete: :cascade, validate: false
  add_foreign_key "session_concurrency_limits", "projects", on_delete: :cascade, validate: false
  add_foreign_key "session_input_assets", "assets", on_delete: :cascade
  add_foreign_key "session_input_assets", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_integrations", "integrations", on_delete: :cascade
  add_foreign_key "session_integrations", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_logs", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_mcp_servers", "mcp_servers", on_delete: :cascade
  add_foreign_key "session_mcp_servers", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_pages", "pages", on_delete: :cascade
  add_foreign_key "session_pages", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_repositories", "repositories", on_delete: :cascade
  add_foreign_key "session_repositories", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_runtime_operations", "session_admissions"
  add_foreign_key "session_skills", "skills", on_delete: :cascade
  add_foreign_key "session_skills", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_tool_stats", "step_runs", on_delete: :nullify
  add_foreign_key "session_tool_stats", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_tools", "terminal_sessions", on_delete: :cascade
  add_foreign_key "session_tools", "tools", on_delete: :cascade
  add_foreign_key "session_trackers", "project_trackers", on_delete: :cascade
  add_foreign_key "session_trackers", "terminal_sessions", on_delete: :cascade
  add_foreign_key "skills", "companies", on_delete: :cascade, validate: false
  add_foreign_key "skills", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_skills_project_company", on_delete: :cascade, validate: false
  add_foreign_key "skills", "projects", on_delete: :cascade, validate: false
  add_foreign_key "solid_queue_blocked_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_claimed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_failed_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_ready_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_recurring_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "solid_queue_scheduled_executions", "solid_queue_jobs", column: "job_id", on_delete: :cascade
  add_foreign_key "step_resource_links", "assets", on_delete: :cascade
  add_foreign_key "step_resource_links", "aws_oidc_roles", on_delete: :cascade
  add_foreign_key "step_resource_links", "azure_roles", on_delete: :cascade
  add_foreign_key "step_resource_links", "config_items", on_delete: :cascade
  add_foreign_key "step_resource_links", "google_roles", on_delete: :cascade
  add_foreign_key "step_resource_links", "integrations", on_delete: :cascade
  add_foreign_key "step_resource_links", "mcp_servers", on_delete: :cascade
  add_foreign_key "step_resource_links", "pages", on_delete: :cascade
  add_foreign_key "step_resource_links", "project_trackers", on_delete: :cascade
  add_foreign_key "step_resource_links", "repositories", on_delete: :cascade
  add_foreign_key "step_resource_links", "skills", on_delete: :cascade
  add_foreign_key "step_resource_links", "steps", on_delete: :cascade
  add_foreign_key "step_resource_links", "tools", on_delete: :cascade
  add_foreign_key "step_runs", "entity_versions", column: "workflow_version_id", on_delete: :nullify
  add_foreign_key "step_runs", "runners"
  add_foreign_key "step_runs", "steps", on_delete: :cascade
  add_foreign_key "step_runs", "terminal_sessions"
  add_foreign_key "step_runs", "workflow_runs", on_delete: :cascade
  add_foreign_key "steps", "agents", on_delete: :nullify
  add_foreign_key "steps", "runners"
  add_foreign_key "steps", "steps", column: "origin_step_id", on_delete: :nullify
  add_foreign_key "steps", "workflows", on_delete: :cascade
  add_foreign_key "sub_step_runs", "step_runs", on_delete: :cascade
  add_foreign_key "sub_step_runs", "sub_steps"
  add_foreign_key "sub_steps", "steps"
  add_foreign_key "sub_steps", "sub_steps", column: "origin_sub_step_id", on_delete: :nullify
  add_foreign_key "task_assets", "board_tasks", on_delete: :cascade
  add_foreign_key "task_assets", "terminal_sessions", column: "shared_in_session_id", on_delete: :nullify
  add_foreign_key "task_assets", "users", column: "author_id", on_delete: :nullify
  add_foreign_key "task_assets", "users", column: "shared_by_id", on_delete: :nullify
  add_foreign_key "task_budget_defaults", "projects", on_delete: :cascade
  add_foreign_key "task_budget_defaults", "workflows", on_delete: :cascade
  add_foreign_key "task_budgets", "board_tasks", on_delete: :cascade
  add_foreign_key "task_budgets", "workflows", on_delete: :cascade
  add_foreign_key "task_comment_mentions", "project_teams", on_delete: :cascade
  add_foreign_key "task_comment_mentions", "task_comments", on_delete: :cascade
  add_foreign_key "task_comment_mentions", "users", column: "resolved_by_id", on_delete: :nullify
  add_foreign_key "task_comment_mentions", "users", on_delete: :cascade
  add_foreign_key "task_comments", "board_tasks", on_delete: :cascade
  add_foreign_key "task_comments", "task_comments", column: "parent_id", on_delete: :cascade
  add_foreign_key "task_comments", "users", column: "author_id", on_delete: :nullify
  add_foreign_key "template_installs", "projects", on_delete: :cascade
  add_foreign_key "template_installs", "users", column: "installed_by_id", on_delete: :nullify
  add_foreign_key "template_setup_items", "template_installs", on_delete: :cascade
  add_foreign_key "terminal_sessions", "agents", column: "configured_agent_id", on_delete: :nullify
  add_foreign_key "terminal_sessions", "companies"
  add_foreign_key "terminal_sessions", "projects", on_delete: :nullify
  add_foreign_key "terminal_sessions", "runner_environments", column: ["runner_environment_id", "runner_id"], primary_key: ["id", "runner_id"], name: "fk_terminal_sessions_environment_runner"
  add_foreign_key "terminal_sessions", "runner_environments", on_delete: :nullify
  add_foreign_key "terminal_sessions", "runners"
  add_foreign_key "terminal_sessions", "runners", column: ["runner_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_terminal_sessions_runner_company"
  add_foreign_key "terminal_sessions", "terminal_sessions", column: "restored_from_session_id", on_delete: :nullify
  add_foreign_key "terminal_sessions", "users", on_delete: :nullify
  add_foreign_key "tool_files", "tools", on_delete: :cascade
  add_foreign_key "tool_results", "step_runs", on_delete: :nullify
  add_foreign_key "tool_results", "terminal_sessions", on_delete: :nullify
  add_foreign_key "tool_results", "tools", on_delete: :cascade
  add_foreign_key "tools", "companies", on_delete: :cascade, validate: false
  add_foreign_key "tools", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_tools_project_company", on_delete: :cascade, validate: false
  add_foreign_key "tools", "projects", on_delete: :cascade, validate: false
  add_foreign_key "tracker_attachments", "projects", on_delete: :cascade
  add_foreign_key "tracker_attachments", "task_assets", on_delete: :nullify
  add_foreign_key "tracker_deliveries", "tracker_subscriptions", on_delete: :cascade
  add_foreign_key "tracker_operations", "project_trackers", on_delete: :cascade
  add_foreign_key "tracker_subscriptions", "integrations", on_delete: :cascade
  add_foreign_key "trigger_bindings", "board_columns", column: "subject_column_id", on_delete: :nullify
  add_foreign_key "trigger_bindings", "chat_conversations", on_delete: :nullify
  add_foreign_key "trigger_bindings", "email_inboxes", on_delete: :nullify
  add_foreign_key "trigger_bindings", "project_teams", column: "run_as_team_id", on_delete: :nullify
  add_foreign_key "trigger_bindings", "project_trackers", on_delete: :restrict
  add_foreign_key "trigger_bindings", "projects", on_delete: :cascade
  add_foreign_key "trigger_bindings", "repositories", on_delete: :cascade
  add_foreign_key "trigger_bindings", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "trigger_bindings", "workflows", on_delete: :cascade
  add_foreign_key "trigger_dispatches", "trigger_bindings", on_delete: :nullify
  add_foreign_key "trigger_dispatches", "trigger_events", on_delete: :cascade
  add_foreign_key "trigger_dispatches", "workflow_runs", on_delete: :nullify
  add_foreign_key "trigger_events", "board_tasks", on_delete: :nullify
  add_foreign_key "trigger_events", "companies", on_delete: :cascade
  add_foreign_key "trigger_events", "projects", on_delete: :nullify
  add_foreign_key "trigger_events", "users", column: "actor_id", on_delete: :nullify
  add_foreign_key "usage_statistics", "terminal_sessions"
  add_foreign_key "user_identities", "identity_providers"
  add_foreign_key "user_identities", "users"
  add_foreign_key "user_session_proofs", "identity_providers"
  add_foreign_key "user_session_proofs", "user_sessions", on_delete: :cascade
  add_foreign_key "user_sessions", "users", column: "impersonator_id", on_delete: :nullify
  add_foreign_key "user_sessions", "users", on_delete: :cascade
  add_foreign_key "user_token_issuances", "companies", on_delete: :cascade
  add_foreign_key "user_token_issuances", "oauth_credentials", on_delete: :nullify
  add_foreign_key "user_token_issuances", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_user_token_issuances_project_company", on_delete: :cascade
  add_foreign_key "user_token_issuances", "projects", on_delete: :cascade
  add_foreign_key "user_token_issuances", "terminal_sessions", on_delete: :cascade
  add_foreign_key "user_token_issuances", "users", column: "acting_for_user_id", on_delete: :cascade
  add_foreign_key "user_token_issuances", "users", column: "session_user_id", on_delete: :nullify
  add_foreign_key "users", "companies", column: "last_company_id", on_delete: :nullify
  add_foreign_key "webauthn_credentials", "users"
  add_foreign_key "webhook_endpoints", "companies", on_delete: :cascade
  add_foreign_key "webhook_endpoints", "projects", on_delete: :cascade
  add_foreign_key "webhook_endpoints", "users", column: "created_by_id", on_delete: :nullify
  add_foreign_key "workflow_resource_links", "assets", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "aws_oidc_roles", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "azure_roles", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "config_items", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "google_roles", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "integrations", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "mcp_servers", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "pages", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "project_trackers", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "repositories", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "skills", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "tools", on_delete: :cascade
  add_foreign_key "workflow_resource_links", "workflows", on_delete: :cascade
  add_foreign_key "workflow_run_assets", "step_runs", column: "produced_by_step_run_id", on_delete: :nullify
  add_foreign_key "workflow_run_assets", "terminal_sessions", column: "shared_in_session_id", on_delete: :nullify
  add_foreign_key "workflow_run_assets", "users", column: "shared_by_id", on_delete: :nullify
  add_foreign_key "workflow_run_assets", "workflow_runs", on_delete: :cascade
  add_foreign_key "workflow_runs", "agent_credentials", column: "failed_agent_credential_id", on_delete: :nullify
  add_foreign_key "workflow_runs", "board_tasks", on_delete: :nullify
  add_foreign_key "workflow_runs", "project_teams", column: "team_id", on_delete: :nullify
  add_foreign_key "workflow_runs", "projects", on_delete: :cascade
  add_foreign_key "workflow_runs", "runners"
  add_foreign_key "workflow_runs", "users", on_delete: :nullify
  add_foreign_key "workflow_runs", "workflow_runs", column: "retried_from_run_id", on_delete: :nullify
  add_foreign_key "workflow_runs", "workflows", on_delete: :cascade
  add_foreign_key "workflows", "companies", on_delete: :cascade, validate: false
  add_foreign_key "workflows", "projects", column: ["project_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_workflows_project_company", on_delete: :cascade, validate: false
  add_foreign_key "workflows", "projects", on_delete: :cascade, validate: false
  add_foreign_key "workflows", "runners"
  add_foreign_key "workflows", "runners", column: ["runner_id", "company_id"], primary_key: ["id", "company_id"], name: "fk_workflows_runner_company"
  add_foreign_key "workflows", "users", column: "published_by_id", on_delete: :nullify
  add_foreign_key "workflows", "workflows", column: "draft_of_id", on_delete: :cascade
  add_foreign_key "youtrack_pairings", "companies", on_delete: :cascade
  add_foreign_key "youtrack_pairings", "integrations", on_delete: :nullify
  add_foreign_key "youtrack_pairings", "projects", on_delete: :cascade
  add_foreign_key "youtrack_pairings", "users", on_delete: :cascade
end
