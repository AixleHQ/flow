# frozen_string_literal: true

# The days a dashboard's JSON is asked for (docs/design/tenant-usage-report.md §7.1),
# read the same way in the admin's copy, /dashboard and an agency's.
module DashboardDays
  extend ActiveSupport::Concern
  include JsonErrorRendering

  included do
    rescue_from Date::Error, with: :refuse_date_range
  end

  private

  def days = [ Date.iso8601(params.require(:from)), Date.iso8601(params.require(:to)) ]

  # How many hours a day is cut to, from its start.
  def day_hours
    hours = Integer(params.require(:hours).to_s, 10, exception: false)
    raise Date::Error, "not a part of a day" unless hours&.between?(1, 23)

    hours
  end

  def refuse_date_range
    render_json_error(:bad_request, "invalid_date_range",
                      "Send valid dates, with the first day no later than the last, and hours from 1 to 23.")
  end

  def camelized(hash) = hash.deep_transform_keys { |key| key.to_s.camelize(:lower) }
end
