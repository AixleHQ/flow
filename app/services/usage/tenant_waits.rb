# frozen_string_literal: true

module Usage
  # Every company's p95 queue wait over a range of UTC days, for the dashboard's
  # table (docs/design/tenant-usage-report.md §7.1). The table sums stored hours,
  # and a percentile does not sum, so the page asks for it per period; the
  # sessions counted are the ones Usage::CompanyBreakdown counts.
  class TenantWaits
    def self.call(...) = new(...).call

    # `company_days`: { company_id => [[first_day, last_day], ...] }, inclusive:
    # only these companies, each only on these days (an agency's clients); nil
    # for every company on every day. `last_day_hours`: how many hours of the last
    # day count, all of them when nil.
    def initialize(from:, to:, last_day_hours: nil, company_days: nil)
      @from = from.to_time(:utc)
      @to = to.to_time(:utc) + (last_day_hours || 24).hours
      @company_days = company_days
    end

    def call
      ranges = @company_days.to_h.flat_map { |id, days| days.map { |first, last| [ id, first, last ] } }
      return [] if @company_days && ranges.empty?

      only = @company_days ? <<~SQL : ""
        AND EXISTS (
          SELECT 1
          FROM unnest(ARRAY[:ids]::bigint[], ARRAY[:starts]::timestamp[], ARRAY[:ends]::timestamp[]) AS seen(company_id, starts_at, ends_at)
          WHERE seen.company_id = ts.company_id AND sa.admitted_at >= seen.starts_at AND sa.admitted_at < seen.ends_at
        )
      SQL
      binds = { from: @from, to: @to, ids: ranges.map(&:first),
                starts: ranges.map { |_, first, _| first.to_time(:utc) },
                ends: ranges.map { |_, _, last| (last + 1).to_time(:utc) } }
      sql = ActiveRecord::Base.sanitize_sql_array([ <<~SQL, binds ])
        SELECT ts.company_id,
               PERCENTILE_CONT(0.95) WITHIN GROUP (ORDER BY EXTRACT(EPOCH FROM sa.admitted_at - sa.created_at)) AS p95
        FROM session_admissions sa
        JOIN terminal_sessions ts ON ts.id = sa.terminal_session_id
        WHERE ts.project_id IS NOT NULL AND ts.company_id IS NOT NULL
          AND sa.admitted_at >= :from AND sa.admitted_at < :to
          #{only}
        GROUP BY ts.company_id
        ORDER BY ts.company_id
      SQL

      ActiveRecord::Base.connection.select_all(sql).map do |row|
        { company_id: row["company_id"].to_i, p95: row["p95"].to_f.round }
      end
    end
  end
end
