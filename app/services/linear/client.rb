# frozen_string_literal: true

module Linear
  # GraphQL client for api.linear.app, failing with Trackers::Error. Linear
  # reports most failures in the body's `errors` — on a 200 or a 400 — and its
  # `extensions.type` is the stable part.
  class Client < Http::VendorClient
    def initialize(credential:, retry_delay: 0.3, sleeper: Kernel.method(:sleep), logger: Rails.logger)
      super(retry_delay: retry_delay, sleeper: sleeper, logger: logger)
      @credential = credential
    end

    def query(document, variables = {}) = request(document, variables, write: false)
    def mutate(document, variables = {}) = request(document, variables, write: true)

    # A file on uploads.linear.app, which wants the same credential as the API.
    def download(url, io:, max_bytes:)
      files.download(url, io: io, max_bytes: max_bytes, headers: @credential.authorization_headers,
                          reauthorize: lambda {
                            @credential.invalidate!
                            @credential.authorization_headers
                          })
    end

    # The bytes of a Trackers::UploadFile to the signed URL `fileUpload` gave,
    # with exactly the headers it named and never the credential.
    def put_file(url, headers:, file:)
      host = URI.parse(url.to_s).host
      Trackers::FileTransfer.new(name: "Linear", hosts: [ host ], open_timeout: AppConfig.open_timeout, logger: @logger)
                            .send_request(:put, url, headers: headers, body: file.io, content_type: file.content_type, size: file.size)
    rescue URI::InvalidURIError
      raise Trackers::Error.new("Linear gave an upload address that is not a URL", code: "provider_error")
    end

    private

    def request(document, variables, write:)
      response = call("POST /graphql", write: write) do
        connection.post("/graphql", { query: document, variables: variables.compact }.to_json, headers) do |req|
          req.options.context = { read: !write }
        end
      end
      parse(response)["data"].to_h
    end

    def vendor = "Linear"

    def log_details(response)
      " complexity=#{response.headers['x-complexity']} remaining=#{response.headers['x-ratelimit-requests-remaining']}"
    end
    def timeout_error(message) = Trackers::Error.new(message, code: "timeout")
    def outcome_unknown(message) = Trackers::Error::OutcomeUnknown.new(message)

    def classify(response)
      errors = Array(parse(response)["errors"])
      return :ok if response.success? && errors.empty?

      { "not_authorized" => :unauthorized, "provider_error" => :server_error,
        "rate_limited" => :throttled }.fetch(error_for(response).code, :failed)
    end

    # Linear's limits are counted per hour: a wait of seconds does not buy a retry.
    def throttle_wait(_retry_after) = nil

    def reauthorize
      @credential.invalidate!
      true
    end

    def error_for(response)
      errors = Array(parse(response)["errors"])
      first = errors.first.to_h
      extensions = first["extensions"].to_h
      type = extensions["type"].to_s.downcase
      message = (extensions["userPresentableMessage"].presence || first["message"].presence ||
                 "Linear returned #{response.status}").to_s.truncate(300)
      Trackers::Error.new(message, code: code_for(response, extensions["code"].to_s.upcase, type, message, errors))
    end

    def code_for(response, code, type, message, errors)
      if response.status == 429 || code == "RATELIMITED" || type == "ratelimited" then "rate_limited"
      elsif response.status == 401 || type.include?("authentication") then "not_authorized"
      elsif response.status == 403 || type == "forbidden" || type.include?("not accessible") then "permission_denied"
      elsif message.match?(/not found|could not find|does not exist/i) then "not_found"
      elsif response.status >= 500 || (errors.empty? && !response.success?) then "provider_error"
      else "validation_failed"
      end
    end

    def headers
      { "Content-Type" => "application/json", "Accept" => "application/json" }.merge(@credential.authorization_headers)
    end

    def parse(response)
      response.body.present? ? JSON.parse(response.body) : {}
    rescue JSON::ParserError
      response.success? ? raise(Trackers::Error.new("Linear returned a non-JSON body", code: "provider_error")) : {}
    end

    def files
      @files ||= Trackers::FileTransfer.new(name: "Linear", hosts: [ AppConfig::UPLOADS_HOST ],
                                            redirect_hosts: [ "storage.googleapis.com" ],
                                            open_timeout: AppConfig.open_timeout, logger: @logger)
    end

    def connection
      @connection ||= self.class.connection(url: AppConfig::API_HOST, open_timeout: AppConfig.open_timeout,
                                            timeout: AppConfig.read_timeout)
    end
  end
end
