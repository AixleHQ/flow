# frozen_string_literal: true

module Usage
  # The admin dashboard's data: one row per company per UTC day (Usage::TenantDays)
  # and the platform's size as it stands. The page sums days into weeks, months and
  # custom ranges itself, and compares each with another stretch of days.
  class TenantReport
    # What one page load carries: a little over a year of days.
    HISTORY = 400.days

    # `agency`: the agency's own dashboard (docs/design/agency-partners.md §8.1) —
    # its clients only, for the days they were attached, without what is ours
    # alone (whether we carry a company, who invoices it, the platform's size).
    def initialize(now: Time.current, agency: nil)
      @agency = agency
      @usage = TenantDays.new(during: (now.utc - HISTORY).beginning_of_day.., agency: agency)
    end

    def to_h
      days = @usage.rows
      report = {
        tenants: tenants(days.pluck(:company_id).uniq),
        days: days,
        measured_through: CompanyUsageHour.maximum(:period_start)&.then { |last| (last + 1.hour).utc.iso8601 },
        snapshot: snapshot
      }
      report[:pricing] = { worker_hour_rate: Settings.pricing.queue_hourly_rate.to_f } if @usage.billing?
      @agency ? report.merge(agency_costs: @usage.agency_costs) : report
    end

    private

    def snapshot
      companies = @agency ? @agency.clients.active : Company.active
      snapshot = {
        companies: companies.count,
        members: CompanyMembership.active.where(company_id: companies.select(:id))
                                  .joins(:user).merge(User.not_deleted).distinct.count(:user_id),
        projects: Project.where(company_id: companies.select(:id)).where(state: "active").count
      }
      return snapshot if @agency

      # The Companies tile counts every active company, measured or not, so its
      # Direct / Agencies split has to come from the same count, and so do the
      # counts per segment the page shows while it filters by segment alone.
      clients = companies.where(id: AgencyAttachment.live.select(:company_id))
      snapshot.merge(agency_clients: clients.count, segments: segment_counts(companies, clients))
    end

    def segment_counts(companies, clients)
      totals = companies.group(:account_segment).count
      client_totals = clients.group(:account_segment).count
      Company::ACCOUNT_SEGMENTS.index_with do |segment|
        { companies: totals.fetch(segment, 0), agency_clients: client_totals.fetch(segment, 0) }
      end
    end

    # An agency is told the status alone, and not who an account is to us.
    def classify(company)
      classifier = Billing::AccountClassification.new(company)
      return classifier.to_h unless @agency

      { account_status: classifier.account_status(with_segment: false),
        account_type: nil, billing_method: nil, account_segment: nil }
    end

    def tenants(company_ids)
      channels = @agency ? {} : Agencies::Spans.live_channels(company_ids)
      Company.where(id: company_ids).order(:name).map do |company|
        classification = classify(company)
        row = { id: company.id, name: company.name, created_at: company.created_at.utc.iso8601, **classification }
        @agency ? row : row.merge(channel: channels[company.id])
      end
    end
  end
end
