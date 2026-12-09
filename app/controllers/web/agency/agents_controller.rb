# frozen_string_literal: true

# The person's agency credentials (docs/design/agency-partners.md §6.6): one per
# runtime, shared by every client they work in. They are connected, ordered and
# removed on the profile inside any of those clients, which stores them on the
# agency; the console only sends the person there.
class Web::Agency::AgentsController < Web::Agency::ApplicationController
  def connect
    client = current_user.company_memberships.active.where(agency_id: @agency.id).includes(:company)
                         .min_by { |row| row.company.name.downcase }&.company
    unless client
      return redirect_to agency_console_path(agency_slug: @agency.slug),
                         alert: "You need at least one client to connect an agent from."
    end

    session[:current_company_id] = client.id
    redirect_to profile_path
  end
end
