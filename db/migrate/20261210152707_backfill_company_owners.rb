# frozen_string_literal: true

# A company's active admins of its own (never a partner agency's) become its owners
# when either they come first by the order CompanyMembership.default_order gives,
# or their address is at the company's own email domain. A company that has an
# owner already is left alone, so a second run changes nothing. Operators move the
# role from /admin afterwards.
class BackfillCompanyOwners < ActiveRecord::Migration[8.1]
  def up
    promoted = execute(<<~SQL.squish)
      UPDATE company_memberships
      SET role = 'owner', updated_at = NOW()
      FROM users, companies
      WHERE users.id = company_memberships.user_id
        AND companies.id = company_memberships.company_id
        AND company_memberships.role = 'admin'
        AND company_memberships.state = 'active'
        AND company_memberships.agency_id IS NULL
        AND NOT EXISTS (
          SELECT 1 FROM company_memberships owners
          WHERE owners.company_id = company_memberships.company_id AND owners.role = 'owner'
        )
        AND (
          company_memberships.id IN (
            SELECT DISTINCT ON (company_id) id
            FROM company_memberships
            WHERE role = 'admin' AND state = 'active' AND agency_id IS NULL
            ORDER BY company_id, accepted_at ASC NULLS FIRST, id
          )
          OR lower(split_part(users.email, '@', 2)) = lower(companies.email_domain)
        )
      RETURNING company_memberships.company_id
    SQL

    companies = promoted.column_values(0).uniq.size
    say "Made #{promoted.ntuples} admins the owners of #{companies} companies"
  end

  def down
    execute("UPDATE company_memberships SET role = 'admin', updated_at = NOW() WHERE role = 'owner'")
  end
end
