# frozen_string_literal: true

module Jira
  # REST client for one site, through Atlassian's gateway
  # (api.atlassian.com/ex/jira/{cloud id}) — the only host either auth mode's
  # token is good for, so a site URL someone typed is never sent a token.
  #
  # Callers pass path SEGMENTS, each encoded on its own, so an issue key or a
  # user-supplied id cannot add a path separator or a query string.
  class Client < Http::VendorClient
    MAX_THROTTLE_WAIT = 10

    # `pool` names the rate-limit pool the requests draw on, when known
    # (Trackers::Jira::Budget).
    def initialize(cloud_id:, credential:, retry_delay: 0.3, logger: Rails.logger, pool: nil,
                   sleeper: Kernel.method(:sleep))
      raise Error.new("This connection has no Jira site", code: "not_configured") if cloud_id.blank?

      super(retry_delay: retry_delay, sleeper: sleeper, logger: logger)
      @cloud_id = cloud_id
      @credential = credential
      @pool = pool
    end

    def get(*segments, params: {}) = request(:get, segments, params: params)
    def post(*segments, body:, params: {}) = request(:post, segments, params: params, body: body)
    def put(*segments, body:, params: {}) = request(:put, segments, params: params, body: body)

    # Not `delete`, so it cannot be reached by a caller that meant Object#delete.
    def request_delete(*segments, body: nil, params: {}) = request(:delete, segments, params: params, body: body)

    # A file's bytes into `io`. Through the gateway like everything else; the
    # gateway may answer with a 303 to Atlassian's media host, which takes a
    # signed URL and no token, so the redirect is followed without one.
    def download(*segments, io:, max_bytes:, params: {})
      files.download(url_for(segments, params), io: io, max_bytes: max_bytes, headers: @credential.authorization_headers,
                                                reauthorize: method(:reauthorized_headers))
    end

    # Multipart POST of one Trackers::UploadFile in the field Jira reads, `file`.
    def upload(*segments, file:)
      parts = [ [ "file", file.io, { filename: file.filename, content_type: file.content_type.presence || "application/octet-stream" } ] ]
      headers = @credential.authorization_headers.merge("Accept" => "application/json", "X-Atlassian-Token" => "no-check")
      files.send_request(:post, url_for(segments, {}), headers: headers, parts: parts,
                                                       reauthorize: -> { reauthorized_headers.merge(headers.except("Authorization")) }).json
    end

    private

    def request(method, segments, params:, body: nil)
      path = build_path(segments)
      response = call("#{method.to_s.upcase} #{path}", write: method != :get) do
        connection.run_request(method, path, body&.to_json, headers(body)) do |req|
          req.params.update(params.compact.transform_keys(&:to_s))
        end.tap { |answer| Trackers::Jira::Budget.observe(@pool, answer.headers) if @pool }
      end
      parse(response)
    end

    def vendor = "Jira"
    def request_id_header = "atl-traceid"
    def timeout_error(message) = Error.new(message, code: "timeout")
    def outcome_unknown(message) = Error::OutcomeUnknown.new(message)

    def reauthorize
      @credential.invalidate!
      true
    end

    # Jira names waits of minutes when a pool is spent; waiting those out is not worth it.
    def throttle_wait(retry_after)
      retry_after if retry_after <= MAX_THROTTLE_WAIT
    end

    def error_for(response)
      status = response.status
      case status
      when 401 then Error.new("Jira rejected this connection's credential", code: "not_authorized", status: 401)
      when 403 then Error.new(message(response, "Jira denied this operation"), code: "permission_denied", status: 403)
      when 404 then Error.new(message(response, "Jira has no such resource, or this connection cannot see it"), code: "not_found", status: 404)
      when 409 then Error.new(message(response), code: "conflict", status: 409)
      when 400, 422 then Error.new(message(response), code: "validation_failed", status: status, details: field_errors(response))
      when 429
        Error.new("Jira is rate limiting this connection", code: "rate_limited", status: 429, details: { retry_after: retry_after(response) })
      when 500..599 then Error.new("Jira returned #{status}", code: "provider_error", status: status)
      else Error.new(message(response), code: "provider_error", status: status)
      end
    end

    def files
      @files ||= Trackers::FileTransfer.new(name: "Jira", hosts: [ URI.parse(AppConfig::API_HOST).host ],
                                            redirect_hosts: [ /\A(?:[a-z0-9-]+\.)?media\.atlassian\.com\z/ ],
                                            open_timeout: AppConfig.open_timeout, logger: @logger)
    end

    def reauthorized_headers
      @credential.invalidate!
      @credential.authorization_headers
    end

    def url_for(segments, params)
      query = params.compact.to_query
      "#{AppConfig::API_HOST.chomp('/')}#{build_path(segments)}#{"?#{query}" if query.present?}"
    end

    def build_path(segments)
      parts = [ "ex", "jira", @cloud_id, "rest" ] + Array(segments).flatten.compact
      "/#{parts.map { |s| ERB::Util.url_encode(s.to_s) }.join('/')}"
    end

    def headers(body)
      base = { "Accept" => "application/json" }
      base["Content-Type"] = "application/json" if body
      base.merge(@credential.authorization_headers)
    end

    def parse(response)
      return {} if response.body.blank?

      JSON.parse(response.body)
    rescue JSON::ParserError
      raise Error.new("Jira returned a non-JSON body", code: "provider_error", status: response.status)
    end

    # Jira's error envelope, trimmed: provider messages reach agents and the browser.
    def message(response, fallback = nil)
      body = error_body(response)
      text = [ *Array(body["errorMessages"]), *body["errors"].to_h.map { |field, error| "#{field}: #{error}" } ].join("; ")
      text.presence&.truncate(500) || fallback || "Jira returned #{response.status}"
    end

    def field_errors(response)
      error_body(response)["errors"].presence
    end

    def error_body(response)
      body = JSON.parse(response.body.to_s)
      body.is_a?(Hash) ? body : {}
    rescue JSON::ParserError
      {}
    end

    def connection
      @connection ||= self.class.connection(url: AppConfig::API_HOST, open_timeout: AppConfig.open_timeout,
                                            timeout: AppConfig.read_timeout)
    end
  end
end
