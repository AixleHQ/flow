# frozen_string_literal: true

module Insights
  # A session's collected logs that carry what its agent's telemetry leaves out, as OTLP log
  # resources for Insights (docs/design/insights-otlp-relay.md §6): one record per line, the
  # line as the body.
  #
  # - The proxy's log, only the entries that kept their body. The proxy keeps the body of the
  #   model calls a runtime's usage is read from (Agents::BaseAdapter#mitm_logged_bodies),
  #   and a reply carries what the CLI's telemetry does not: Grok's cost, Kiro's credits per
  #   call.
  # - The agent's own transcripts its adapter names (Agents::BaseAdapter#transcript_for_insights?),
  #   every line: Antigravity's token counts and Kiro's session cost are only there.
  class LogRecords
    PROXY_LOG = "http.log"
    KINDS = {
      proxy: { event: "aixle_flow.http_log", service: "aixle-flow-proxy" },
      transcript: { event: "aixle_flow.transcript", service: "aixle-flow-transcript" }
    }.freeze
    LOG_NAME = "aixle_flow.log.name"
    OMITTED = "<omitted:"
    TIME_KEYS = %w[ts timestamp created_at].freeze
    # Per resource, so one log becomes several outbox rows that the relay merges up to
    # Insights' request limits.
    MAX_RECORDS = 200
    MAX_JSON_BYTES = 8.megabytes

    # The kind of records a collected log makes, or nil for a log Insights does not get.
    def self.kind_of(name, adapter)
      return :proxy if name == PROXY_LOG

      :transcript if adapter.transcript_for_insights?(name)
    end

    # `since` leaves out the lines written before it: a restored session's transcripts come
    # back from the checkpoint with the lines the session it restores already sent.
    def self.each_resource(log, kind:, name:, since: nil, &)
      new(log, kind: kind, name: name, since: since).each_resource(&)
    end

    def initialize(log, kind:, name:, since: nil)
      @log = log
      @kind = KINDS.fetch(kind)
      @proxy = kind == :proxy
      @name = name
      @since = since
    end

    def each_resource
      return enum_for(:each_resource) unless block_given?
      return if @log.blank?

      records = []
      bytes = 0
      @log.each_line do |line|
        record = record(line.chomp)
        next unless record

        if records.any? && (records.size >= MAX_RECORDS || bytes + line.bytesize > MAX_JSON_BYTES)
          yield resource(records)
          records = []
          bytes = 0
        end
        records << record
        bytes += line.bytesize
      end
      yield resource(records) if records.any?
    end

    private

    def record(line)
      entry = JSON.parse(line)
      return unless entry.is_a?(Hash)
      return if @proxy && !kept_body?(entry["body"])

      time = time_of(entry)
      return if @since && time && time < @since

      { "timeUnixNano" => time && (time.to_r * 1_000_000_000).to_i.to_s,
        "body" => { "stringValue" => line },
        "attributes" => [ string_attribute("event.name", @kind[:event]), string_attribute(LOG_NAME, @name) ] }.compact
    rescue JSON::ParserError
      nil
    end

    def kept_body?(body) = body.is_a?(String) && body.present? && !body.start_with?(OMITTED)

    def time_of(entry)
      Time.iso8601(entry.values_at(*TIME_KEYS).compact.first.to_s)
    rescue ArgumentError
      nil
    end

    def resource(records)
      { "resource" => { "attributes" => [ string_attribute("service.name", @kind[:service]) ] },
        "scopeLogs" => [ { "scope" => { "name" => @kind[:event] }, "logRecords" => records } ] }
    end

    def string_attribute(key, value) = { "key" => key, "value" => { "stringValue" => value } }
  end
end
