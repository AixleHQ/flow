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

    # The page's worker-seconds of an hour (workerSecondsOf in aggregate.ts), over
    # the hours of one class: by the hour, not by the day's last class, so a
    # company that starts paying at noon keeps its morning as trial.
    CLASS_SECONDS = "COALESCE(ROUND(SUM(offered_seconds + occupied_seconds * LEAST(1.0, unlimited_seconds / 3600.0)) " \
                    "FILTER (WHERE billing_class = '%<billing_class>s')), 0)::bigint"

    FREE_AGGREGATES = {
      trial_seconds: format(CLASS_SECONDS, billing_class: "trial"),
      managed_seconds: format(CLASS_SECONDS, billing_class: "managed")
    }.freeze

    # The part of a `paying` hour its company was still on the trial for. A class
    # is one for the whole hour, and the company's state some ten minutes after
    # it, so the hour a trial converts in reads as paying from its start.
    TRIAL_BEFORE_PAYING = <<~SQL.squish.freeze
      JOIN (SELECT company_id, billing_state, occurred_at AS started_at,
                   LEAD(occurred_at) OVER (PARTITION BY company_id ORDER BY occurred_at, id) AS ended_at
            FROM company_billing_state_changes) trials
        ON trials.company_id = company_usage_hours.company_id AND trials.billing_state = 'trialing'
       AND trials.ended_at > company_usage_hours.period_start
       AND trials.started_at < company_usage_hours.period_start + interval '1 hour'
    SQL
    TRIAL_BEFORE_PAYING_SECONDS =
      "ROUND(SUM(EXTRACT(EPOCH FROM LEAST(trials.ended_at, company_usage_hours.period_start + interval '1 hour') " \
      "- GREATEST(trials.started_at, company_usage_hours.period_start))) * #{Billing::Trial::WORKERS})::bigint".freeze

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
      report[:pricing] = { worker_hour_rate: Settings.pricing.queue_hourly_rate.to_f } if billing?
      @agency ? report.merge(agency_costs: agency_costs) : report
    end

    private

    # What we bill and what we give away: ours alone, and only where we host,
    # since nobody else's invoice is priced at our list price.
    def billing? = @agency.nil? && Deployment.saas?

    def daily_rows
      aggregates = billing? ? AGGREGATES.merge(FREE_AGGREGATES) : AGGREGATES
      scope = CompanyUsageHour.where(period_start: @since..)
      scope = scope.where(company_id: @spans.keys) if @spans
      rows = scope.group(:company_id, DAY)
                  .order(DAY, :company_id)
                  .pluck(:company_id, DAY, *aggregates.values.map { |sql| Arel.sql(sql) })
                  .map do |company_id, day, *values|
                    { company_id: company_id, day: day.iso8601, **aggregates.keys.zip(values).to_h }
                  end
      billing? ? with_billed(rows) : rows
    end

    def with_billed(rows)
      billed = BilledSeconds.new(since: @since).by_company_and_day
      trial = trial_seconds_before_paying
      rows.map do |row|
        key = [ row[:company_id], row[:day] ]
        row.merge(billed.fetch(key, BilledSeconds::COLUMNS.index_with(0)),
                  trial_seconds: row[:trial_seconds] + trial.fetch(key, 0))
      end
    end

    def trial_seconds_before_paying
      day = Arel.sql("(date_trunc('day', company_usage_hours.period_start))::date")
      CompanyUsageHour.where(period_start: @since.., billing_class: "paying").joins(TRIAL_BEFORE_PAYING)
                      .group("company_usage_hours.company_id", day)
                      .pluck("company_usage_hours.company_id", day, Arel.sql(TRIAL_BEFORE_PAYING_SECONDS))
                      .to_h { |company_id, date, seconds| [ [ company_id, date.iso8601 ], seconds ] }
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
