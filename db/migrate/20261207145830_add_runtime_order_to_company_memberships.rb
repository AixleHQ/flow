# frozen_string_literal: true

# A member's runtimes in the order a step that pins none tries them
# (docs/design/runtime-order.md). It replaces the single default credential, so
# every member starts with the order that default already gave them: the default
# first, then the rest newest first, as the old fallback picked them.
# `default_agent_credential_id` stays for one release, until no running pod reads it.
class AddRuntimeOrderToCompanyMemberships < ActiveRecord::Migration[8.1]
  def up
    add_column :company_memberships, :runtime_order, :string, array: true, default: [], null: false

    execute <<~SQL.squish
      UPDATE company_memberships
      SET runtime_order = ordered.agent_types
      FROM (
        SELECT m.id AS membership_id,
               array_agg(c.agent_type ORDER BY COALESCE(c.id = m.default_agent_credential_id, FALSE) DESC,
                                               c.created_at DESC, c.id DESC) AS agent_types
        FROM company_memberships m
        JOIN agent_credentials c ON c.user_id = m.user_id AND c.company_id = m.company_id
        GROUP BY m.id
      ) ordered
      WHERE company_memberships.id = ordered.membership_id
    SQL
  end

  def down
    remove_column :company_memberships, :runtime_order
  end
end
