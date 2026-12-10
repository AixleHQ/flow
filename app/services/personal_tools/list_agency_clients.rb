# frozen_string_literal: true

module PersonalTools
  # docs/design/agency-partners.md §6.5: the agency's clients, for someone on its staff.
  class ListAgencyClients < Base
    tool do
      display_name "List Agency Clients"
      description "List the client workspaces of the partner agencies you work for, with since when each is a " \
                  "client and whether you work in it (and the company id to use in other tools when you do)."
      audience :user
      tags :account
      read_only
      returns agencies: [ { id: :integer, name: :string, slug: :string,
                            clients: [ { name: :string, since: :string, company_id: :integer?,
                                         you_work_here: :boolean } ] } ]
      param :agency_id, type: :integer, description: "Only this agency's clients."
    end

    def execute
      return success(agencies: []) unless Agencies.enabled?

      staff = AgencyMembership.active.where(user_id: user.id).includes(:agency)
      staff = staff.where(agency_id: params[:agency_id]) if params[:agency_id].present?
      reachable = membership_company_ids.to_set
      agencies = staff.map(&:agency).reject(&:terminated?).sort_by(&:name).map do |agency|
        { id: agency.id, name: agency.name, slug: agency.slug, clients: clients(agency, reachable) }
      end
      success(agencies: agencies)
    end

    private

    def clients(agency, reachable)
      agency.attachments.live.includes(:company).sort_by { |a| a.company.name.downcase }.map do |attachment|
        company = attachment.company
        { name: company.name, since: attachment.starts_at.utc.iso8601,
          company_id: (company.id if reachable.include?(company.id)), you_work_here: reachable.include?(company.id) }
      end
    end
  end
end
