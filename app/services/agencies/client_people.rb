# frozen_string_literal: true

module Agencies
  # The agency's people inside one client, with their role there and when they
  # last ran something, for the console's client page and Settings → Partner.
  module ClientPeople
    module_function

    def for(company, agency)
      rows = company.company_memberships.active.where(agency_id: agency.id).includes(:user).to_a
      last_runs = TerminalSession.where(company_id: company.id, user_id: rows.map(&:user_id))
                                 .group(:user_id).maximum(:created_at)
      rows.sort_by { |row| row.user.name.to_s.downcase }.map do |row|
        { id: row.user_id, name: row.user.name, email: row.user.email, role: row.role.to_s,
          last_active_at: last_runs[row.user_id]&.utc&.iso8601 }
      end
    end
  end
end
