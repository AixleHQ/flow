# frozen_string_literal: true

require "net/http"

module Youtrack
  # REST client for one YouTrack instance, failing with Trackers::Error.
  #
  # The base URL is the customer's, possibly a self-hosted server, so every
  # request goes through SafeHttp: the host is resolved once, refused when it is
  # private, and dialed at the address that was checked. Only https; redirects
  # are not followed (one would resend the token); the body is bounded.
  class Client < Http::VendorClient
    MAX_BYTES = 4.megabytes
    RETRYABLE = [ 502, 503, 504 ].freeze
    UNSENT_ERRORS = [ Net::OpenTimeout, SocketError, Errno::ECONNREFUSED, Errno::EHOSTUNREACH ].freeze
    TRANSPORT_ERRORS = [ Net::ReadTimeout, Errno::ECONNRESET, EOFError, OpenSSL::SSL::SSLError ].freeze

    def initialize(base_url:, token:, retry_delay: 0.3, sleeper: Kernel.method(:sleep), logger: Rails.logger)
      super(retry_delay: retry_delay, sleeper: sleeper, logger: logger)
      @base_url = base_url.to_s.chomp("/")
      @token = token.to_s
    end

    def get(path, params = {}) = request(:get, path, params: params)
    def post(path, body, params = {}) = request(:post, path, params: params, body: body)
    def delete(path) = request(:delete, path)

    # A file's signed `url` (relative, and carrying its own credential): fetched
    # from the instance's origin with no token, since the signature is one.
    def download(url, io:, max_bytes:)
      origin = URI.parse(@base_url)
      files.download(URI.join("#{origin.scheme}://#{origin.host}:#{origin.port}", url.to_s).to_s, io: io, max_bytes: max_bytes)
    rescue URI::InvalidURIError
      raise Trackers::Error.new("YouTrack gave a file address that is not a URL", code: "provider_error")
    end

    # Multipart POST of one Trackers::UploadFile; YouTrack answers with the created entities.
    def upload(path, file, params = {})
      uri = uri_for(path, params)
      parts = [ [ "file", file.io, { filename: file.filename, content_type: file.content_type.presence || "application/octet-stream" } ] ]
      response = files.send_request(:post, uri.to_s, headers: { "Authorization" => "Bearer #{@token}", "Accept" => "application/json" },
                                                     parts: parts)
      response.json
    end

    private

    # Ids and statuses only in the log; a query string carries issue text and logins.
    def request(method, path, params: {}, body: nil)
      uri = uri_for(path, params)
      response = call("#{method.upcase} #{uri.path}", write: method != :get) { perform(method, uri, body) }
      parse(response.body)
    rescue SafeHttp::UnsafeUrl => e
      raise Trackers::Error.new("The YouTrack URL #{e.message}", code: "validation_failed")
    end

    def vendor = "YouTrack"

    # A 500 is YouTrack's own failure on this request and meets the same one again.
    def retry_server_error?(response) = RETRYABLE.include?(response.status)
    def unsent_errors = UNSENT_ERRORS
    def transport_errors = TRANSPORT_ERRORS
    def timeout_error(message) = Trackers::Error.new(message, code: "timeout")
    def outcome_unknown(message) = Trackers::Error::OutcomeUnknown.new(message)

    def throttle_wait(_retry_after) = nil

    def error_for(response)
      message = provider_message(response.body)
      case response.status
      when 300..399
        Trackers::Error.new("YouTrack redirected the request; enter the instance's final URL", code: "validation_failed")
      when 401 then Trackers::Error.new("YouTrack rejected the Aixle Flow app's token", code: "not_authorized")
      when 403 then Trackers::Error.new(message || "The token's account may not do this in YouTrack", code: "permission_denied")
      when 404 then Trackers::Error.new(message || "YouTrack has no such entity, or the token cannot see it", code: "not_found")
      when 409 then Trackers::Error::Conflict.new(message || "YouTrack refused a conflicting change")
      when 429 then Trackers::Error.new("YouTrack is rate limiting this connection", code: "rate_limited")
      when 400..499 then Trackers::Error.new(message || "YouTrack refused the request (#{response.status})", code: "validation_failed")
      else Trackers::Error.new("YouTrack failed (#{response.status})", code: "provider_error")
      end
    end

    def files
      host = URI.parse(@base_url).host
      @files ||= Trackers::FileTransfer.new(name: "YouTrack", hosts: [ host ], open_timeout: Config.open_timeout,
                                            trusted_hosts: Config.trusted_hosts, logger: @logger)
    end

    def uri_for(path, params)
      uri = URI.parse("#{@base_url}#{path}")
      raise Trackers::Error.new("The YouTrack URL must use https", code: "validation_failed") unless uri.scheme == "https"

      query = params.compact.map { |key, value| [ key.to_s, value.to_s ] }
      uri.query = URI.encode_www_form(query) if query.any?
      uri
    rescue URI::InvalidURIError
      raise Trackers::Error.new("The YouTrack URL is not a URL", code: "validation_failed")
    end

    def perform(method, uri, body)
      write = method != :get
      http = SafeHttp.http_for(uri, open_timeout: Http::Deadline.timeout(Config.open_timeout, write: write),
                                    read_timeout: Http::Deadline.timeout(Config.read_timeout, write: write),
                                    trusted_hosts: Config.trusted_hosts)
      http.verify_mode = OpenSSL::SSL::VERIFY_PEER
      text = +""
      response = http.start do |connection|
        connection.request(build(method, uri, body)) do |incoming|
          incoming.read_body do |chunk|
            text << chunk
            raise Trackers::Error.new("YouTrack's answer is too large", code: "provider_error") if text.bytesize > MAX_BYTES
          end
        end
      end
      Response.new(status: response.code.to_i, headers: response.to_hash.transform_values(&:first), body: text)
    end

    def build(method, uri, body)
      request = { get: Net::HTTP::Get, post: Net::HTTP::Post, delete: Net::HTTP::Delete }.fetch(method).new(uri)
      request["Authorization"] = "Bearer #{@token}"
      request["Accept"] = "application/json"
      if body
        request["Content-Type"] = "application/json"
        request.body = JSON.generate(body)
      end
      request
    end

    def parse(text)
      text.blank? ? {} : JSON.parse(text)
    rescue JSON::ParserError
      raise Trackers::Error.new("YouTrack answered with something other than JSON — is this the instance's URL?",
                                code: "provider_error")
    end

    def provider_message(text)
      body = JSON.parse(text.to_s)
      message = body["error_description"].presence || body["error"].presence if body.is_a?(Hash)
      message&.to_s&.truncate(300)
    rescue JSON::ParserError
      nil
    end
  end
end
