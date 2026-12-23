# frozen_string_literal: true

module Bitbucket
  # REST 2.0 client for one credential.
  #
  # The host is fixed and every path segment is encoded on its own, so a
  # workspace, slug or `{uuid}` from a caller cannot add a path separator or a
  # query. Pagination follows only the `page` parameter of Bitbucket's `next`
  # link, re-asked on our own path: no provider-supplied URL is ever fetched.
  class Client < Http::VendorClient
    BASE_PATH = "/2.0"

    REDIRECTS = [ 301, 302, 303, 307, 308 ].freeze
    MAX_REDIRECTS = 2

    Redirected = Data.define(:path)
    Response = Data.define(:status, :body, :headers)

    attr_reader :credential

    def initialize(credential:, logger: Rails.logger, sleeper: Kernel.method(:sleep))
      super(sleeper: sleeper, logger: logger)
      @credential = credential
    end

    def get(*segments, params: {}) = request(:get, segments, params: params)

    def post(*segments, body: nil, params: {}, raw: false)
      request(:post, segments, params: params, body: body, raw: raw)
    end

    def put(*segments, body:, params: {}) = request(:put, segments, params: params, body: body)

    # Not `delete`, so it cannot be reached by a caller that meant Object#delete.
    def request_delete(*segments, params: {}) = request(:delete, segments, params: params)

    # One page and the cursor of the next one (nil on the last page). The cursor
    # is the `page` value Bitbucket put in its `next` link — a number on most
    # endpoints, an opaque token on some.
    def page(*segments, params: {}, cursor: nil)
      body = get(*segments, params: cursor.present? ? params.merge(page: cursor) : params)
      [ Array(body["values"]), next_cursor(body) ]
    end

    # Every value across pages, bounded by `limit` and `max_pages`; the second
    # element says whether more were left behind.
    def paginate(*segments, params: {}, limit: 1000, max_pages: 20)
      values = []
      cursor = nil
      max_pages.times do
        items, cursor = page(*segments, params: params, cursor: cursor)
        values.concat(items)
        break if cursor.nil? || values.size >= limit
      end
      [ values.first(limit), values.size > limit || cursor.present? ]
    end

    private

    def request(method, segments, params:, body: nil, raw: false, redirects: 0)
      path = build_path(segments)
      response = call("#{method.to_s.upcase} #{path}", write: method != :get) do
        connection.run_request(method, path, body&.to_json, headers(body)) do |req|
          req.params.update(params.compact.transform_keys(&:to_s))
        end
      end
      return follow_redirect(response, method, raw, redirects) if REDIRECTS.include?(response.status)

      raw ? Response.new(status: response.status, body: parse(response), headers: response.headers.to_h) : parse(response)
    end

    # Bitbucket answers some reads with a redirect to another path on its own API
    # host — a pull request's diffstat and diff do. Such a read is followed; a
    # redirect anywhere else is refused, because the request carries the token.
    def follow_redirect(response, method, raw, redirects)
      location = URI.parse(response.headers["location"].to_s)
      on_api = "#{location.scheme}://#{location.host}" == AppConfig::API_HOST && location.path.start_with?("#{BASE_PATH}/")
      unless method == :get && on_api && redirects < MAX_REDIRECTS
        raise Error.new("Bitbucket redirected this request away from its API", code: "provider_error", status: response.status)
      end

      request(:get, Redirected.new(path: location.path), params: Rack::Utils.parse_query(location.query.to_s),
                                                         raw: raw, redirects: redirects + 1)
    rescue URI::InvalidURIError
      raise Error.new("Bitbucket redirected this request to an unreadable address", code: "provider_error", status: response.status)
    end

    def classify(response) = REDIRECTS.include?(response.status) ? :ok : super

    def vendor = "Bitbucket"
    def request_id_header = "x-request-id"
    def timeout_error(message) = Error.new(message, code: "timeout")
    def outcome_unknown(message) = Error::OutcomeUnknown.new(message)

    # One retry, and only with a different credential: a second 401 is Bitbucket
    # refusing the identity, not the token.
    def reauthorize
      fresh = credential.refresh or return false
      @credential = fresh
      true
    end

    def error_for(response)
      case response.status
      when 401 then Error::NotAuthorized.new("Bitbucket rejected this connection's credential")
      when 403 then Error::PermissionDenied.new(message_of(response, "Bitbucket denied this operation"))
      when 404 then Error::NotFound.new
      when 409 then Error::Conflict.new(message_of(response))
      when 429
        retry_after = retry_after(response)
        Error::RateLimited.new("Bitbucket is rate-limiting this connection", retry_after: retry_after.positive? ? retry_after : nil)
      when 400, 422 then Error::ValidationFailed.new(message_of(response), details: fields_of(response))
      when 500..599 then Error.new("Bitbucket returned #{response.status}", code: "provider_error", status: response.status)
      else Error.new(message_of(response), code: "provider_error", status: response.status)
      end
    end

    def build_path(segments)
      return segments.path if segments.is_a?(Redirected)

      parts = Array(segments).flatten.compact.map { |segment| ERB::Util.url_encode(segment.to_s) }
      raise ArgumentError, "a Bitbucket path needs at least one segment" if parts.empty?

      "#{BASE_PATH}/#{parts.join('/')}"
    end

    def headers(body)
      headers = { "Accept" => "application/json" }
      headers["Content-Type"] = "application/json" if body
      headers.merge(credential.authorization_headers)
    end

    def parse(response)
      return {} if response.body.blank?

      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      raise Error.new("Bitbucket returned a non-JSON body", code: "provider_error", status: response.status)
    end

    def next_cursor(body)
      link = body["next"].presence or return
      Rack::Utils.parse_query(URI.parse(link).query.to_s)["page"].presence
    rescue URI::InvalidURIError
      nil
    end

    # Bitbucket's envelope: {"type": "error", "error": {"message", "detail", "fields"}}.
    # Trimmed, because provider text reaches agent context and the browser.
    def message_of(response, fallback = nil)
      error = error_of(response)
      text = [ error["message"], error["detail"] ].compact_blank.uniq.join(": ")
      text.presence&.truncate(500) || fallback || "Bitbucket returned #{response.status}"
    end

    def fields_of(response) = error_of(response)["fields"].presence

    def error_of(response)
      body = JSON.parse(response.body.to_s)
      body.is_a?(Hash) && body["error"].is_a?(Hash) ? body["error"] : {}
    rescue JSON::ParserError
      {}
    end

    def connection
      # Bitbucket repeats a parameter for several values (`state=OPEN&state=MERGED`)
      # and ignores Rails' `state[]=` form.
      @connection ||= self.class.connection(url: AppConfig::API_HOST, open_timeout: AppConfig.open_timeout,
                                            timeout: AppConfig.read_timeout) do |f|
        f.options.params_encoder = Faraday::FlatParamsEncoder
      end
    end
  end
end
