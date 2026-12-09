# frozen_string_literal: true

require "net/http"
require "json"
require "cgi"

module Cursor
  # Cursor::Api — thin HTTP API layer for Cursor's dashboard usage endpoints.
  #
  # Mirrors Codex::Api's split: this layer owns the transport — host, paths, the
  # WorkOS session cookie, request/response shape and JSON parsing — while
  # `Agents::CursorCliAdapter` owns which windows to surface and how to map them
  # onto the usage card. No vendor URL, header or status code leaks past it.
  #
  # The dashboard is authenticated with the same cookie the IDE sends,
  # `WorkosCursorSessionToken=<subject>::<jwt>`. The JWT is the `accessToken` the
  # CLI stores, and `subject` is its `sub` claim — so no extra credential is
  # configured: both halves come from the stored token.
  class Api
    class ApiError < StandardError; end
    class TransportError < ApiError; end
    class TimeoutError < ApiError; end
    class ParseError < ApiError; end

    class HTTPError < ApiError
      attr_reader :status, :body

      def initialize(message, status: nil, body: nil)
        super(message)
        @status = status
        @body   = body
      end
    end

    # 401 is the one status with a domain meaning — the stored token has expired
    # and the CLI re-signs in on next use — so it gets its own class.
    class UnauthorizedError < HTTPError; end

    DASHBOARD_ORIGIN = "https://cursor.com"
    USAGE_SUMMARY_URL = "#{DASHBOARD_ORIGIN}/api/usage-summary"
    DASHBOARD_SERVICE_URL = "https://api2.cursor.sh/aiserver.v1.DashboardService"

    HTTP_TIMEOUTS = { open: 5, read: 10 }.freeze

    class << self
      # The plan/usage summary the dashboard's usage view shows. This is the
      # primary source for plan windows and the per-model pool split.
      #
      # @param access_token [String] the Cursor access token (a JWT)
      # @return [Hash]
      # @raise [UnauthorizedError] when the token is rejected
      # @raise [ApiError] on any other transport, status or parse failure
      def usage_summary(access_token:)
        request = Net::HTTP::Get.new(URI(USAGE_SUMMARY_URL))
        headers(access_token).each { |key, value| request[key] = value }
        perform(request, op: "usage_summary")
      end

      # The account the token signs in as: `userId`, and `teamId` for a team seat.
      #
      # @return [Hash]
      # @raise [UnauthorizedError] when the token is rejected
      # @raise [ApiError] on any other transport, status or parse failure
      def me(access_token:)
        dashboard_rpc("GetMe", {}, access_token: access_token, op: "me")
      end

      # One page of the account's usage events, newest first: `usageEventsDisplay` and
      # `totalUsageEventsCount`. Without team_id Cursor answers from the account's own
      # usage, which is empty for a seat whose usage the team holds (seen 2026-12-08 for
      # a team's owner); with it, a team owner gets every member's events.
      #
      # @return [Hash]
      # @raise [UnauthorizedError] when the token is rejected, or the team is not the token's
      # @raise [ApiError] on any other transport, status or parse failure
      def usage_events(access_token:, start_ms:, end_ms:, page:, page_size:, team_id: nil)
        body = { startDate: start_ms.to_s, endDate: end_ms.to_s, page: page, pageSize: page_size }
        body[:teamId] = team_id if team_id
        dashboard_rpc("GetFilteredUsageEvents", body, access_token: access_token, op: "usage_events")
      end

      private

      def dashboard_rpc(method, body, access_token:, op:)
        request = Net::HTTP::Post.new(URI("#{DASHBOARD_SERVICE_URL}/#{method}"))
        request["Authorization"] = "Bearer #{access_token}"
        request["Content-Type"] = "application/json"
        request["Connect-Protocol-Version"] = "1"
        request.body = body.to_json
        perform(request, op: op)
      end

      def perform(request, op:)
        uri = request.uri
        response = Net::HTTP.start(
          uri.hostname, uri.port,
          use_ssl: true,
          open_timeout: HTTP_TIMEOUTS[:open],
          read_timeout: HTTP_TIMEOUTS[:read]
        ) { |http| http.request(request) }

        assert_ok!(response, op: op)
        parse_json(response, op: op)
      rescue Timeout::Error => e
        # Net::OpenTimeout and Net::ReadTimeout both inherit from Timeout::Error.
        raise TimeoutError, e.message
      rescue ApiError
        raise
      rescue StandardError => e
        raise TransportError, e.message
      end

      def headers(access_token)
        {
          "Cookie" => cursor_session_cookie(access_token),
          "Accept" => "application/json",
          "Origin" => DASHBOARD_ORIGIN,
          "Referer" => "#{DASHBOARD_ORIGIN}/dashboard"
        }
      end

      # The cookie Cursor's dashboard sends: `<subject>::<jwt>`, with the subject
      # URL-escaped and the JWT carried raw (its base64url alphabet is cookie-safe).
      def cursor_session_cookie(access_token)
        subject = jwt_subject(access_token)
        "WorkosCursorSessionToken=#{CGI.escape(subject.to_s)}%3A%3A#{access_token}"
      end

      # The unverified `sub` claim of a JWT, or nil when the token is not one.
      def jwt_subject(token)
        segments = token.to_s.split(".")
        return nil unless segments.size == 3

        payload = JSON.parse(Base64.urlsafe_decode64(base64_pad(segments[1])))
        payload.is_a?(Hash) ? payload["sub"] : nil
      rescue StandardError
        nil
      end

      def base64_pad(segment)
        segment + ("=" * ((4 - (segment.length % 4)) % 4))
      end

      def assert_ok!(response, op:)
        return if response.is_a?(Net::HTTPSuccess)

        message = "#{op} failed: HTTP #{response.code}"
        status = response.code.to_i
        raise UnauthorizedError.new(message, status: status, body: response.body.to_s) if status == 401

        raise HTTPError.new(message, status: status, body: response.body.to_s)
      end

      def parse_json(response, op:)
        body = JSON.parse(response.body.to_s)
        raise ParseError, "#{op} failed: expected a JSON object" unless body.is_a?(Hash)

        body
      rescue JSON::ParserError
        raise ParseError, "#{op} failed: invalid JSON response"
      end
    end
  end
end
