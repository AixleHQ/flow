# frozen_string_literal: true

require "posthog/mcp"

module Analytics
  # PostHog MCP analytics for the personal MCP server: a `$mcp_tool_call` event
  # for every tool call, plus the handshake and listing events PostHog's MCP
  # dashboards count, attributed to the person the token belongs to.
  #
  # Metadata only: which tool, how long it took, whether it failed, which client
  # called. The SDK's payload capture is off, and so are the arguments it would
  # add to every tool's schema (`context`, `llm_model`, `conversation_id`).
  module MCPCalls
    OPTIONS = {
      context: false,
      capture_model: false,
      enable_conversation_id: false,
      capture_parameters: false,
      capture_responses: false,
      capture_error_messages: false,
      enable_exception_autocapture: false
    }.freeze

    module_function

    # A call here belongs to no one company, so a person in any company that has
    # analytics off reports none of their calls.
    def instrument(server, user:)
      return unless Analytics.enabled?

      companies = user.companies.to_a
      return unless companies.all? { |company| Analytics.enabled_for?(company) }

      properties = {
        "via" => "mcp",
        "app_version" => Settings.app.version,
        "internal_company" => companies.any? { |company| Context.internal?(company) },
        "$geoip_disable" => true
      }
      PostHog::MCP.instrument(server, Delivery.new, identify: { distinct_id: user.id.to_s },
                                                    event_properties: ->(_request, _extra) { properties },
                                                    **OPTIONS)
    end

    # The client the SDK hands each event to: Analytics' own job, so the request
    # never waits on PostHog and there is no second sender to flush.
    class Delivery
      def capture(event:, distinct_id:, properties:, timestamp:, uuid:, **sdk)
        CaptureJob.perform_later(
          "event" => event, "distinct_id" => distinct_id,
          "properties" => JSON.parse(properties.merge("$lib" => sdk[:_lib], "$lib_version" => sdk[:_lib_version]).to_json),
          "timestamp" => timestamp.to_time.utc.iso8601(3), "uuid" => uuid
        )
      end
    end
  end
end
