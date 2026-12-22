# frozen_string_literal: true

module Pages
  # When a page stops being served, as a person or an agent writes it: "never", a day, or
  # a time (docs/design/interactive-pages.md §6.4). `Page#expires_at` nil means never.
  module Expiry
    NEVER = "never"
    DAY = /\A\d{4}-\d{2}-\d{2}\z/
    TIME = /\A\d{4}-\d{2}-\d{2}T\d{2}:\d{2}/
    FORMAT = "a day (YYYY-MM-DD, served to the end of it in UTC), an ISO 8601 time with its offset, or \"never\""

    class Invalid < StandardError; end

    module_function

    def parse(value, now: Time.current)
      text = value.to_s.strip
      return nil if text.casecmp?(NEVER)

      time = read(text)
      raise Invalid, "expires_at must be in the future; to stop serving a page now, disable it" if time <= now

      time
    end

    # What a call that brings `expires_at` sets, or nothing: a blank value never means "never".
    def attrs(params, now: Time.current)
      value = params[:expires_at]
      value.blank? ? {} : { expires_at: parse(value, now: now) }
    end

    def read(text)
      # `iso8601` alone reads a fragment such as "30" as a day of this month.
      raise ArgumentError, "not a day or a time" unless DAY.match?(text) || TIME.match?(text)

      day = Date.iso8601(text.first(10))
      DAY.match?(text) ? day.in_time_zone("UTC").end_of_day : Time.find_zone!("UTC").iso8601(text)
    rescue ArgumentError
      raise Invalid, "expires_at must be #{FORMAT}"
    end
    private_class_method :read
  end
end
