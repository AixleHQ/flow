# frozen_string_literal: true

module Usage
  # How long one company's sessions waited because every worker it had was busy,
  # over an analytics period (docs/design/worker-priorities.md §7.6). Read by the
  # company's own admins, so it carries waits alone: no share of all sessions, no
  # time at capacity, nothing a reader could turn into idle workers.
  #
  # A wait counts when all the company's workers were busy as the session joined
  # the queue and its project still had room under its own maximum. Any other
  # wait is one that more workers would not have shortened. An hour's workers are
  # the ones the ledger measured (company_usage_hours), so the hour under way is
  # not in yet, and a project's maximum is today's: its past values are not kept.
  class WorkerWaits
    WAITED = CompanyBreakdown::WAITED

    ProjectWaits = Data.define(:id, :sessions, :seconds, :p95)
    # The waits of the sessions that joined the queue in one UTC hour.
    HourWaits = Data.define(:at, :sessions, :seconds)
    # `longest_at_current_workers`: the longest wait that began with at least as
    # many workers busy as the company has now. Nil once it has more than that,
    # since those waits say nothing about the workers it has today.
    Result = Data.define(:sessions, :seconds, :median, :p95, :longest_at_current_workers, :projects, :hours)

    def self.call(...) = new(...).call

    # `range`: a span of time, both ends included (AnalyticsPeriod::Window#range).
    def initialize(company:, range:)
      @company = company
      @range = range
    end

    # Nil when nothing waited, and when no wait was long enough to suggest adding
    # workers: a short spike shows nothing.
    def call
      groups = rows.group_by { |row| row["grouping"].to_i }
      total = groups[3]&.first
      return nil if total.nil? || total["longest"].to_f < SessionAdmissionPolicy.add_workers_after

      Result.new(
        sessions: total["sessions"].to_i,
        seconds: total["seconds"].to_f.round,
        median: total["median"].to_f.round,
        p95: total["p95"].to_f.round,
        longest_at_current_workers: total["longest_at_current_workers"]&.to_f&.round,
        projects: projects(groups.fetch(1, [])),
        hours: hours(groups.fetch(2, []))
      )
    end

    private

    def projects(rows)
      rows.map do |row|
        ProjectWaits.new(id: row["project_id"].to_i, sessions: row["sessions"].to_i,
                         seconds: row["seconds"].to_f.round, p95: row["p95"].to_f.round)
      end.sort_by { |project| [ -project.seconds, project.id ] }
    end

    def hours(rows)
      rows.map do |row|
        HourWaits.new(at: row["hour"].utc, sessions: row["sessions"].to_i, seconds: row["seconds"].to_f.round)
      end.sort_by(&:at)
    end

    # A sweep over admit and release events counts the workers held, by the
    # company and by each project, at the moment a session joins the queue. At one
    # instant a release comes before a join and a join before an admission, so a
    # hand-over is not two workers and a session is not ahead of itself.
    def rows
      ActiveRecord::Base.connection.select_all(ActiveRecord::Base.sanitize_sql_array([ <<~SQL, binds ])).to_a
        WITH admissions AS (
          SELECT sa.id, ts.project_id, sa.created_at, sa.admitted_at, sa.released_at
          FROM session_admissions sa
          JOIN terminal_sessions ts ON ts.id = sa.terminal_session_id
          WHERE ts.company_id = :company_id AND ts.project_id IS NOT NULL
            AND sa.admitted_at IS NOT NULL AND sa.created_at <= :to
            AND (sa.released_at IS NULL OR sa.released_at > :from)
        ),
        events AS (
          SELECT GREATEST(admitted_at, :from) AS at, 1 AS change, CAST(NULL AS bigint) AS joined, project_id
          FROM admissions WHERE admitted_at <= :to
          UNION ALL
          SELECT released_at, -1, CAST(NULL AS bigint), project_id FROM admissions WHERE released_at <= :to
          UNION ALL
          SELECT created_at, 0, id, project_id FROM admissions
          WHERE created_at >= :from AND admitted_at - created_at > :waited * INTERVAL '1 second'
        ),
        swept AS (
          SELECT joined,
                 SUM(change) OVER (ORDER BY at, change ROWS UNBOUNDED PRECEDING) AS held,
                 SUM(change) OVER (PARTITION BY project_id ORDER BY at, change ROWS UNBOUNDED PRECEDING) AS held_by_project
          FROM events
        ),
        waits AS (
          SELECT a.project_id, h.period_start AS hour, s.held,
                 EXTRACT(EPOCH FROM a.admitted_at - a.created_at) AS seconds
          FROM swept s
          JOIN admissions a ON a.id = s.joined
          JOIN company_usage_hours h
            ON h.company_id = :company_id AND h.period_start = date_trunc('hour', a.created_at)
          LEFT JOIN session_concurrency_limits l
            ON l.scope_type = 'Project' AND l.scope_id = a.project_id
          WHERE h.offered_seconds > 0 AND s.held * 3600 >= h.offered_seconds
            AND (l.max_sessions IS NULL OR s.held_by_project < l.max_sessions
                 OR l.max_sessions * 3600 >= h.offered_seconds)
        )
        SELECT GROUPING(project_id, hour) AS grouping, project_id, hour,
               COUNT(*) AS sessions, SUM(seconds) AS seconds, MAX(seconds) AS longest,
               PERCENTILE_CONT(0.5) WITHIN GROUP (ORDER BY seconds) AS median,
               PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY seconds) AS p95,
               MAX(seconds) FILTER (WHERE held >= :workers) AS longest_at_current_workers
        FROM waits
        GROUP BY GROUPING SETS ((), (project_id), (hour))
      SQL
    end

    def binds
      { company_id: @company.id, from: @range.begin, to: @range.end, waited: WAITED,
        workers: Billing::EffectiveCapacity.for_company(@company.id) }
    end
  end
end
