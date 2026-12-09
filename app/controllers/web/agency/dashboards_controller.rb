# frozen_string_literal: true

# The agency's dashboard (docs/design/agency-partners.md §8.1): the admin's, over
# the agency's clients only, for the days they were attached.
class Web::Agency::DashboardsController < Web::Agency::ApplicationController
  def show
    report = Usage::TenantReport.new(agency: @agency).to_h
    render inertia: "Agency/Dashboard", props: {
      report: report.deep_transform_keys { |key| key.to_s.camelize(:lower) },
      base: agency_dashboard_path(agency_slug: @agency.slug)
    }
  end
end
