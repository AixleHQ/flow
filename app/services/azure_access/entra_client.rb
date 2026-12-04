# frozen_string_literal: true

module AzureAccess
  # App-owned seam over the Azure calls an Azure role makes: Entra's token endpoint with Flow's
  # signed JWT as the client assertion, and ARM's subscription list for Verify. Tests stub this
  # class with FakeEntraClient (docs/testing.md R2/R3); Entra's answers come out as AzureAccess
  # errors, sorted by the AADSTS codes Microsoft documents.
  class EntraClient
    AccessToken = Data.define(:token, :expires_at)
    Subscription = Data.define(:id, :name)

    LOGIN_HOST = "https://login.microsoftonline.com"
    ARM_SUBSCRIPTIONS_URL = "https://management.azure.com/subscriptions?api-version=2022-12-01"
    CLIENT_ASSERTION_TYPE = "urn:ietf:params:oauth:client-assertion-type:jwt-bearer"
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 15

    TRUST_CODES = %w[70021 700211 700212 700213 70025 700027 50027].freeze
    IDENTITY_CODES = %w[700016 90002 900023 7000112].freeze
    RESOURCE_CODES = %w[500011 70011].freeze

    def token(tenant_id:, client_id:, assertion:, scope:)
      response = connection.post("#{LOGIN_HOST}/#{tenant_id}/oauth2/v2.0/token") do |req|
        req.headers["Content-Type"] = "application/x-www-form-urlencoded"
        req.body = URI.encode_www_form(grant_type: "client_credentials", client_id: client_id, scope: scope,
                                       client_assertion_type: CLIENT_ASSERTION_TYPE, client_assertion: assertion)
      end
      body = parse(response)
      if response.status == 200 && body["access_token"].present?
        return AccessToken.new(token: body["access_token"], expires_at: Time.current + body["expires_in"].to_i)
      end

      raise token_error(response.status, body)
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed => e
      raise ProviderError, "Microsoft Entra did not answer: #{e.class.name.demodulize}"
    end

    def subscriptions(access_token)
      response = connection.get(ARM_SUBSCRIPTIONS_URL) { |req| req.headers["Authorization"] = "Bearer #{access_token}" }
      body = parse(response)
      unless response.status == 200
        raise ProviderError, "Azure Resource Manager answered #{response.status}: #{body.dig('error', 'message')}"
      end

      Array(body["value"]).map { |sub| Subscription.new(id: sub["subscriptionId"], name: sub["displayName"]) }
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed => e
      raise ProviderError, "Azure Resource Manager did not answer: #{e.class.name.demodulize}"
    end

    private

    def token_error(status, body)
      description = body["error_description"].to_s.split(/\r?\n/).first.to_s
      code = description[/AADSTS(\d+)/, 1]
      message = description.presence || "Entra answered #{status} #{body['error']}".strip
      error_class(code).new(message, entra_code: code)
    end

    def error_class(code)
      return TrustError if TRUST_CODES.include?(code)
      return IdentityError if IDENTITY_CODES.include?(code)
      return ResourceError if RESOURCE_CODES.include?(code)

      ProviderError
    end

    def parse(response)
      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      {}
    end

    def connection
      @connection ||= Faraday.new do |f|
        f.options.open_timeout = OPEN_TIMEOUT
        f.options.timeout = READ_TIMEOUT
        f.adapter Faraday.default_adapter
      end
    end
  end
end
