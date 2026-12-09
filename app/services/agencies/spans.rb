# frozen_string_literal: true

module Agencies
  # The days each client was the agency's (docs/design/agency-partners.md §4.3), for
  # reports that must show only those.
  module Spans
    module_function

    # { company_id => [[first_day, last_day_or_nil], ...] }, UTC days.
    def of(agency)
      agency.attachments.order(:starts_at).pluck(:company_id, :starts_at, :ends_at)
            .each_with_object(Hash.new { |h, k| h[k] = [] }) do |(company_id, starts_at, ends_at), spans|
              spans[company_id] << [ starts_at.utc.to_date, ends_at&.utc&.to_date ]
            end
    end

    # Whether `day` (a Date or an ISO 8601 day) falls in one of the spans.
    def cover?(spans, day)
      day = Date.iso8601(day) if day.is_a?(String)
      Array(spans).any? { |first, last| day >= first && (last.nil? || day <= last) }
    end

    # The first and last day the agency may see of one client in `from..to`, or nil.
    def clamp(spans, from, to)
      return nil if spans.blank?

      first = [ from, spans.map(&:first).min ].max
      ends = spans.map(&:last)
      last = ends.include?(nil) ? to : [ to, ends.max ].min
      first <= last ? [ first, last ] : nil
    end

    # The agency each company is attached to now, by name; Direct is nil.
    def live_channels(company_ids)
      AgencyAttachment.live.where(company_id: company_ids).joins(:agency).pluck(:company_id, "agencies.name").to_h
    end
  end
end
