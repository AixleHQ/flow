# frozen_string_literal: true

# What the agency's dashboard fetches for its selected days: the p95 waits of its
# clients and one client's breakdown, cut to the days it was the agency's.
class Web::Agency::DashboardCompaniesController < Web::Agency::ApplicationController
  rescue_from Date::Error, with: :refuse_date_range

  def waits
    from, to = days
    return refuse_date_range if to < from

    rows = Usage::TenantWaits.call(from: from, to: to, company_ids: spans.keys)
    render json: rows.map { |row| camelized(row) }
  end

  def show
    company = client or return refuse_client
    from, to = clamped(company)
    return refuse_days unless from

    render json: camelized(breakdown(company, from, to).to_h)
  end

  def hours
    company = client or return refuse_client
    from, to = clamped(company)
    return refuse_days unless from

    day = Date.iso8601(params.require(:day))
    return refuse_days unless Agencies::Spans.cover?(spans[company.id], day)

    render json: camelized({ day: day.iso8601, hours: breakdown(company, from, to).hours_of(day) })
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

  def clamped(company)
    from, to = days
    Agencies::Spans.clamp(spans[company.id], from, to)
  end

  def breakdown(company, from, to) = Usage::CompanyBreakdown.new(company, from: from, to: to, time_zone: params[:time_zone])
  def days = [ Date.iso8601(params.require(:from)), Date.iso8601(params.require(:to)) ]
  def camelized(hash) = hash.deep_transform_keys { |key| key.to_s.camelize(:lower) }
end
