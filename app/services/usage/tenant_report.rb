# frozen_string_literal: true

module Usage
  # The admin dashboard's data: one row per company per UTC day, summed from
  # company_usage_hours, and the platform's size as it stands. The page sums days
  # into weeks, months and custom ranges itself, and compares each with the
  # period before.
  class TenantReport
    # What one page load carries: a little over a year of days.
    HISTORY = 400.days

    DAY = Arel.sql("(date_trunc('day', period_start))::date")

    # Each column with how a day combines its hours. The billing class of a day
    # is the one its last measured hour had.
    AGGREGATES = {
      hours: "COUNT(*)",
      offered_seconds: "SUM(offered_seconds)",
      occupied_seconds: "SUM(occupied_seconds)",
      unlimited_seconds: "SUM(unlimited_seconds)",
      limit_min: "MIN(limit_min)",
      limit_max: "MAX(limit_max)",
      peak_workers: "MAX(peak_workers)",
      sessions_queued: "SUM(sessions_queued)",
      sessions_admitted: "SUM(sessions_admitted)",
      wait_seconds_total: "SUM(wait_seconds_total)",
      wait_seconds_max: "MAX(wait_seconds_max)",
      sessions_succeeded: "SUM(sessions_succeeded)",
      sessions_failed: "SUM(sessions_failed)",
      billing_class: "(ARRAY_AGG(billing_class ORDER BY period_start DESC))[1]"
    }.freeze

    # `agency`: the agency's own dashboard (docs/design/agency-partners.md §8.1) —
    # its clients only, for the days they were attached, without what is ours
    # alone (whether we carry a company, who invoices it, the platform's size).
    def initialize(now: Time.current, agency: nil)
      @since = (now.utc - HISTORY).beginning_of_day
      @agency = agency
      @spans = agency && Agencies::Spans.of(agency)
    end

    def to_h
      days = daily_rows
      days = days.select { |row| Agencies::Spans.cover?(@spans[row[:company_id]], row[:day]) } if @spans
      report = {
        tenants: tenants(days.pluck(:company_id).uniq),
        days: days,
        measured_through: CompanyUsageHour.maximum(:period_start)&.then { |last| (last + 1.hour).utc.iso8601 },
        snapshot: snapshot
      }
      @agency ? report.merge(agency_costs: agency_costs) : report
    end

    private

    def daily_rows
      scope = CompanyUsageHour.where(period_start: @since..)
      scope = scope.where(company_id: @spans.keys) if @spans
      scope.group(:company_id, DAY)
                      .order(DAY, :company_id)
                      .pluck(:company_id, DAY, *AGGREGATES.values.map { |sql| Arel.sql(sql) })
                      .map do |company_id, day, *values|
                        { company_id: company_id, day: day.iso8601, **AGGREGATES.keys.zip(values).to_h }
                      end
    end

    # The model cost of the sessions the agency's own people ran in each client,
    # per UTC day of the attachment (§8.1). A person is the agency's there while
    # their row carries its agency_id, which a revoked row keeps.
    def agency_costs
      day = Arel.sql("(date_trunc('day', terminal_sessions.created_at))::date")
      TerminalSession.where(created_at: @since.., company_id: @spans.keys)
                     .joins("JOIN company_memberships ON company_memberships.user_id = terminal_sessions.user_id " \
                            "AND company_memberships.company_id = terminal_sessions.company_id")
                     .where(company_memberships: { agency_id: @agency.id })
                     .joins(:usage_statistic)
                     .group("terminal_sessions.company_id", day).order(day, "terminal_sessions.company_id")
                     .pluck("terminal_sessions.company_id", day, Arel.sql("SUM(usage_statistics.cost_cents)"))
                     .filter_map do |company_id, date, cost|
                       next unless Agencies::Spans.cover?(@spans[company_id], date)

                       { company_id: company_id, day: date.iso8601, cost_cents: cost.to_i }
                     end
    end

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
