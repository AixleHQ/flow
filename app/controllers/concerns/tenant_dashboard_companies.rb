# frozen_string_literal: true

# What the dashboard fetches for its selected days (docs/design/tenant-usage-report.md
# §7.1): every company's p95 wait for the table, and one company's queue in
# detail when it is opened. Served under /admin to a superadmin and under
# /dashboard to a dashboard viewer (§7.2); each controller guards its own.
module TenantDashboardCompanies
  extend ActiveSupport::Concern
  include JsonErrorRendering

  included do
    rescue_from Date::Error, with: :refuse_date_range
  end

  def waits
    from, to = days
    return refuse_date_range if to < from

    render json: Usage::TenantWaits.call(from: from, to: to).map { |row| camelized(row) }
  end

  def show
    company = Company.find(params[:id])
    from, to = days
    return refuse_date_range if to < from

    render json: camelized(breakdown(company, from, to).to_h)
  end

  def hours
    company = Company.find(params[:id])
    from, to = days
    return refuse_date_range if to < from

    day = Date.iso8601(params.require(:day))
    render json: camelized({ day: day.iso8601, hours: breakdown(company, from, to).hours_of(day) })
  end

  private

  def refuse_date_range
    render_json_error(:bad_request, "invalid_date_range", "Send valid dates, with the first day no later than the last.")
  end

  def breakdown(company, from, to) = Usage::CompanyBreakdown.new(company, from: from, to: to, time_zone: params[:time_zone])

  def days = [ Date.iso8601(params.require(:from)), Date.iso8601(params.require(:to)) ]

  def camelized(hash) = hash.deep_transform_keys { |key| key.to_s.camelize(:lower) }
end
