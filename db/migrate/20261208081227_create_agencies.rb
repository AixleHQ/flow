# frozen_string_literal: true

# docs/design/agency-partners.md: partners who bring workspaces and work inside them.
class CreateAgencies < ActiveRecord::Migration[8.1]
  def change
    create_table :agencies do |t|
      t.string :name, null: false
      t.string :slug, null: false, index: { unique: true }
      t.string :state, null: false, default: "active"
      t.string :contact_email
      t.text :notes
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
    end

    create_table :agency_memberships do |t|
      t.references :agency, null: false, foreign_key: { on_delete: :cascade }
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.string :role, null: false, default: "member"
      t.string :client_role, null: false, default: "employee"
      t.boolean :all_clients, null: false, default: false
      t.string :state, null: false, default: "invited"
      t.string :runtime_order, array: true, null: false, default: []
      t.string :position
      t.string :preferred_agent_language, null: false, default: "en"
      t.references :invited_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :invited_at
      t.datetime :accepted_at
      t.timestamps
      t.index %i[agency_id user_id], unique: true
    end

    create_table :agency_client_assignments do |t|
      t.references :agency_membership, null: false, foreign_key: { on_delete: :cascade }
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
      t.index %i[agency_membership_id company_id], unique: true, name: "index_agency_client_assignments_unique"
    end

    create_table :agency_attachments do |t|
      t.references :agency, null: false, foreign_key: { on_delete: :cascade }
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.datetime :starts_at, null: false
      t.datetime :ends_at
      t.string :source, null: false
      t.string :ended_reason
      t.references :approved_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :ended_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.index :company_id, unique: true, where: "ends_at IS NULL", name: "index_agency_attachments_one_live_per_company"
      t.check_constraint "ends_at IS NULL OR ends_at >= starts_at", name: "agency_attachments_ends_after_start"
    end

    create_table :agency_client_requests do |t|
      t.references :agency, null: false, foreign_key: { on_delete: :cascade }
      t.string :kind, null: false
      t.string :state, null: false, default: "pending"
      t.string :email, null: false
      t.string :workspace_name
      t.references :company, foreign_key: { on_delete: :cascade }
      t.references :requested_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.references :answered_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :answered_at
      t.references :approved_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.datetime :approved_at
      t.datetime :expires_at, null: false
      t.timestamps
      t.index %i[agency_id state]
      t.index %i[company_id state]
      t.check_constraint "kind <> 'proposal' OR workspace_name IS NOT NULL", name: "agency_client_requests_proposal_names_workspace"
    end

    create_table :agency_own_workspaces do |t|
      t.references :agency, null: false, foreign_key: { on_delete: :cascade }
      t.references :company, null: false, foreign_key: { on_delete: :cascade }, index: { unique: true }
      t.timestamps
    end

    create_table :notification_company_mutes do |t|
      t.references :user, null: false, foreign_key: { on_delete: :cascade }
      t.references :company, null: false, foreign_key: { on_delete: :cascade }
      t.timestamps
      t.index %i[user_id company_id], unique: true
    end

    add_reference :company_memberships, :agency, foreign_key: true

    change_column_null :agent_credentials, :company_id, true
    add_reference :agent_credentials, :agency, foreign_key: { on_delete: :cascade }
    add_index :agent_credentials, %i[user_id agency_id agent_type], unique: true, where: "agency_id IS NOT NULL",
                                                                   name: "index_agent_credentials_on_user_agency_agent"
    add_check_constraint :agent_credentials, "num_nonnulls(company_id, agency_id) = 1",
                         name: "agent_credentials_one_owner"

    add_column :users, :inbox_digest, :boolean, null: false, default: false
    add_column :users, :inbox_digest_sent_at, :datetime
  end
end
