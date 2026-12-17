# frozen_string_literal: true

module AzureDevops
  # REST client for one resolved connection.
  #
  # Everything that could be attacker-influenced is constrained here rather than
  # at each call site: the host is fixed, every path component is encoded
  # separately, the api-version is chosen per endpoint family, and no
  # provider-supplied URL is ever fetched. Callers pass path SEGMENTS, never a
  # path string.
  class Client < Http::VendorClient
    # A single global api-version does not exist for this API. Git and Work Item
    # cores are GA at 7.1; work item comments are still only published under a
    # preview version. Appending one number to everything silently 404s or, worse,
    # silently returns a differently-shaped body.
    API_VERSIONS = {
      default: "7.1",
      git: "7.1",
      wit: "7.1",
      # Comments have never left preview. The revision suffix is part of the
      # contract — dropping it does not fall back to GA, it fails.
      wit_comments: "7.1-preview.4",
      core: "7.1",
      build: "7.1",
      # Policy Evaluations has never left preview either, and says so rather
      # than falling back: asking for plain 7.1 gets a 400
      # VssInvalidPreviewVersionException, which is how PR-policy gates spent
      # every probe reporting `validation_failed` instead of a verdict.
      policy: "7.1-preview.1",
      # Connection Data (who the token is) is published only as a preview.
      location: "7.1-preview.1"
    }.freeze

    def initialize(credential:, organization:, logger: Rails.logger, sleeper: Kernel.method(:sleep))
      super(sleeper: sleeper, logger: logger)
      @credential = credential
      @organization = organization
    end

    attr_reader :credential, :organization

    def get(*segments, params: {}, family: :default, project: nil)
      request(:get, segments, params: params, family: family, project: project)
    end

    def post(*segments, body:, params: {}, family: :default, project: nil, content_type: "application/json")
      request(:post, segments, params: params, family: family, project: project,
                               body: body, content_type: content_type)
    end

    # Azure's reviewer endpoints are PUT on the reviewer itself, not PATCH and
    # not POST on the collection. Sending the wrong verb does not 404 — it lands
    # on a different handler that complains about `isFlagged`/`hasDeclined`,
    # which reads like a payload problem and is not one.
    def put(*segments, body:, params: {}, family: :default, project: nil, content_type: "application/json")
      request(:put, segments, params: params, family: family, project: project,
                              body: body, content_type: content_type)
    end

    def patch(*segments, body:, params: {}, family: :default, project: nil, content_type: "application/json")
      request(:patch, segments, params: params, family: family, project: project,
                                body: body, content_type: content_type)
    end

    # Named `request_delete` rather than `delete` so it cannot be reached by a
    # caller that meant Object#delete on a collection.
    def request_delete(*segments, params: {}, family: :default, project: nil)
      request(:delete, segments, params: params, family: family, project: project)
    end

    # Follows Azure's `x-ms-continuationtoken` header across pages, bounded by
    # `max_pages` and `limit`. The continuation token is a provider value echoed
    # back as a query parameter — no provider-supplied URL is ever fetched.
    def paginate(*segments, params: {}, family: :default, project: nil, limit: 100, max_pages: 10, key: "value")
      out = []
      token = nil
      max_pages.times do
        page_params = params.dup
        page_params[:continuationToken] = token if token.present?
        response = request(:get, segments, params: page_params, family: family, project: project, raw: true)

        out.concat(Array(parse_body(response)[key]))
        token = response.headers["x-ms-continuationtoken"].presence
        break if token.blank? || out.size >= limit
      end

      [ out.first(limit), out.size > limit || token.present? ]
    end

    private

    def request(method, segments, params:, family:, project:, body: nil, content_type: nil, raw: false)
      url = build_url(segments, project: project)
      query = params.compact.merge("api-version" => API_VERSIONS.fetch(family, API_VERSIONS[:default]))

      response = call("#{method.to_s.upcase} #{url}", write: method != :get) do
        connection.run_request(method, url, serialize(body, content_type), request_headers(content_type)) do |req|
          req.params.update(query.transform_keys(&:to_s))
        end
      end
      raw ? response : parse_body(response)
    end

    def vendor = "Azure"
    def request_id_header = "x-vss-e2eid"
    def timeout_error(message) = Error.new(message, code: "timeout")
    def outcome_unknown(message) = OutcomeUnknown.new(message)

    # Exactly one reacquisition and one retry. The token provider authenticates
    # the app; a second 401 means Azure is refusing the identity, not the token.
    def reauthorize
      credential.invalidate!
      true
    end

    # Azure publishes a delay rather than a fixed requests-per-minute quota, and
    # can attach one to a SUCCESSFUL response too. Only the 429 is retried; a
    # successful write carrying Retry-After must never be replayed.
    def error_for(response)
      case response.status
      when 401 then NotAuthorized.new("Azure rejected the credential for this connection")
      when 403 then PermissionDenied.new("Azure denied this operation")
      when 404 then NotFound.new("Azure has no such resource, or this identity cannot see it")
      when 409, 412 then Conflict.new(azure_message(response))
      when 429 then RateLimited.new("Azure is throttling this connection", retry_after: retry_after(response))
      when 400, 422 then ValidationFailed.new(azure_message(response), details: azure_details(response))
      when 500..599 then Error.new("Azure returned #{response.status}", code: "provider_error", status: response.status)
      else Error.new(azure_message(response), code: "azure_error", status: response.status)
      end
    end

    # Every segment is encoded on its own, so an Azure project literally named
    # "A/B" or "Customer Platform" cannot inject a path separator, and no caller
    # can smuggle `..` or a query string through an identifier.
    def build_url(segments, project:)
      parts = [ ERB::Util.url_encode(organization) ]
      parts << ERB::Util.url_encode(project.to_s) if project.present?
      parts.concat(Array(segments).flatten.compact.map { |s| ERB::Util.url_encode(s.to_s) })
      "/#{parts.join('/')}"
    end

    def request_headers(content_type)
      headers = { "Accept" => "application/json" }
      headers["Content-Type"] = content_type if content_type
      headers.merge(credential.authorization_headers)
    end

    def serialize(body, content_type)
      return nil if body.nil?
      return body if body.is_a?(String)

      content_type.to_s.include?("json") ? body.to_json : body
    end

    def parse_body(response)
      return {} if response.body.blank?

      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      raise Error.new("Azure returned a non-JSON body", code: "provider_error", status: response.status)
    end

    # Azure's error envelope. Returned verbatim only after being trimmed to one
    # line — provider messages reach agent context and the browser.
    def azure_message(response)
      body = begin
        JSON.parse(response.body.to_s)
      rescue StandardError
        {}
      end
      body["message"].presence&.to_s&.truncate(500) || "Azure returned #{response.status}"
    end

    def azure_details(response)
      body = begin
        JSON.parse(response.body.to_s)
      rescue StandardError
        {}
      end
      body["typeKey"].presence
    end

    def connection
      @connection ||= self.class.connection(url: AppConfig.api_host, open_timeout: AppConfig.open_timeout,
                                            timeout: AppConfig.read_timeout)
    end
  end
end
