# frozen_string_literal: true

# What the agency's dashboard fetches for its selected days: the p95 waits of its
# clients and one client's breakdown, cut to the days it was the agency's.
class Web::Agency::DashboardCompaniesController < Web::Agency::ApplicationController
  rescue_from Date::Error, with: :refuse_date_range

  def waits
    from, to = days
    return refuse_date_range if to < from

    seen = spans.transform_values { |own| Agencies::Spans.within(own, from, to) }
    rows = Usage::TenantWaits.call(from: from, to: to, company_days: seen)
    render json: rows.map { |row| camelized(row) }
  end

  def show
    company = client or return refuse_client
    seen = days_of(company)
    return refuse_days if seen.empty?

    render json: camelized(breakdown(company, seen).to_h)
  end

  def hours
    company = client or return refuse_client
    seen = days_of(company)
    return refuse_days if seen.empty?

    # A day of the viewer's time zone, so at either end of an attachment it can be one the UTC
    # spans do not name. No check against them: the breakdown counts the client's days alone.
    day = Date.iso8601(params.require(:day))
    render json: camelized({ day: day.iso8601, hours: breakdown(company, seen).hours_of(day) })
  end

  private

  def refuse_date_range
    render_json_error(:bad_request, "invalid_date_range", "Send valid dates, with the first day no later than the last.")
  end

  def refuse_client
    render_json_error(:not_found, "not_found", "This company is not a client of the agency.")
  end

  def refuse_days
    render_json_error(:bad_request, "invalid_date_range", "The company was not the agency's client on these days.")
  end

  def spans = @spans ||= Agencies::Spans.of(@agency)

  def client
    Company.find_by(id: params[:id]).then { |company| company if company && spans.key?(company.id) }
  end

  def days_of(company) = Agencies::Spans.within(spans[company.id], *days)

  def breakdown(company, seen)
    Usage::CompanyBreakdown.new(company, from: seen.first.first, to: seen.last.last, days: seen, time_zone: params[:time_zone])
  end

  def days = [ Date.iso8601(params.require(:from)), Date.iso8601(params.require(:to)) ]
  def camelized(hash) = hash.deep_transform_keys { |key| key.to_s.camelize(:lower) }
end
