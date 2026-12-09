# frozen_string_literal: true

# The member's single default runtime, replaced by `runtime_order` one release ago
# (docs/design/runtime-order.md). Nothing in this release reads or writes it.
#
# Dropped without an `ignored_columns` release first: a pod still on the previous
# release puts the column in every INSERT, so a membership created between DB Migrate
# and the end of the rollout (an accepted invitation, a sign-up) fails and has to be
# retried.
class RemoveDefaultAgentCredentialFromCompanyMemberships < ActiveRecord::Migration[8.1]
  def change
    remove_foreign_key :company_memberships, :agent_credentials, column: :default_agent_credential_id, on_delete: :nullify
    remove_index :company_memberships, :default_agent_credential_id
    remove_column :company_memberships, :default_agent_credential_id, :bigint
  end
end
