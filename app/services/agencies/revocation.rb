# frozen_string_literal: true

module Agencies
  # An operator takes one of an agency's people out of one client
  # (docs/design/agency-partners.md §6.3). The row is derived, so the agency's
  # own record changes: the client leaves the person's list, and a person who had
  # every client is given every client but this one.
  module Revocation
    module_function

    def call(row)
      staff = AgencyMembership.find_by(agency_id: row.agency_id, user_id: row.user_id)
      if staff.nil?
        row.revoke! unless row.revoked?
        return
      end

      AgencyMembership.transaction do
        remaining = staff.client_company_ids - [ row.company_id ]
        staff.update!(all_clients: false) if staff.all_clients?
        staff.assign_clients!(remaining)
      end
    end
  end
end
