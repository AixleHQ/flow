# frozen_string_literal: true

module GoogleAccess
  # App-owned seam over the Google calls a service account role makes: Google STS's token
  # exchange, IAM Credentials' generateAccessToken, and tokeninfo for Verify. Tests stub
  # this class with FakeGoogleStsClient (docs/testing.md R2/R3); Google's answers come out
  # as GoogleAccess errors. Messages in the mapping were seen in the spike
  # (docs/design/google-integration.md §9, §13).
  class StsClient
    AccessToken = Data.define(:token, :expires_at)
    TokenInfo = Data.define(:email, :scopes, :expires_in)

    STS_URL = "https://sts.googleapis.com/v1/token"
    IAM_CREDENTIALS_URL = "https://iamcredentials.googleapis.com/v1/projects/-/serviceAccounts/%<email>s:generateAccessToken"
    TOKENINFO_URL = "https://oauth2.googleapis.com/tokeninfo"
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 15

    # An issuer Google could not read. Not seen in the spike (it uploaded its keys), so
    # matched loosely; anything else STS refuses is about the token itself.
    KEY_FETCH_FAILURE = /fetch|retriev|jwks|discovery|openid-configuration|unreachable/i
    DISABLED_API = /has not been used in project|is disabled|SERVICE_DISABLED|accessNotConfigured/

    # The STS audience is the provider's full resource name, `//iam.googleapis.com/…`
    # (the token's `aud` claim may carry `https:` in front, §5.2).
    def federated_token(provider:, subject_token:)
      response = post_form(STS_URL, grant_type: "urn:ietf:params:oauth:grant-type:token-exchange",
                                    audience: "//iam.googleapis.com/#{provider}",
                                    scope: "https://www.googleapis.com/auth/cloud-platform",
                                    requested_token_type: "urn:ietf:params:oauth:token-type:access_token",
                                    subject_token_type: "urn:ietf:params:oauth:token-type:jwt",
                                    subject_token: subject_token)
      body = parse(response)
      return body["access_token"] if response.status == 200 && body["access_token"].present?

      raise sts_error(response.status, body)
    end

    def service_account_token(service_account_email:, federated_token:, scopes:, lifetime_seconds:)
      url = format(IAM_CREDENTIALS_URL, email: ERB::Util.url_encode(service_account_email))
      response = connection.post(url) do |req|
        req.headers["Authorization"] = "Bearer #{federated_token}"
        req.headers["Content-Type"] = "application/json"
        req.body = { scope: scopes, lifetime: "#{lifetime_seconds}s" }.to_json
      end
      body = parse(response)
      if response.status == 200 && body["accessToken"].present?
        return AccessToken.new(token: body["accessToken"], expires_at: Time.iso8601(body["expireTime"]))
      end

      raise iam_error(response.status, body)
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed => e
      raise ProviderError, "Google did not answer: #{e.class.name.demodulize}"
    rescue ArgumentError => e
      raise ProviderError, "IAM Credentials returned an unreadable expiry: #{e.message}"
    end

    def tokeninfo(access_token)
      response = post_form(TOKENINFO_URL, access_token: access_token)
      body = parse(response)
      raise ProviderError.new(body["error_description"].presence || "tokeninfo answered #{response.status}",
                              google_code: body["error"]) unless response.status == 200

      TokenInfo.new(email: body["email"].presence, scopes: body["scope"].to_s.split, expires_in: body["expires_in"].to_i)
    end

    private

    def post_form(url, params)
      connection.post(url) do |req|
        req.headers["Content-Type"] = "application/x-www-form-urlencoded"
        req.body = URI.encode_www_form(params)
      end
    rescue Faraday::TimeoutError, Faraday::ConnectionFailed => e
      raise ProviderError, "Google did not answer: #{e.class.name.demodulize}"
    end

    def parse(response)
      JSON.parse(response.body.to_s)
    rescue JSON::ParserError
      {}
    end

    def sts_error(status, body)
      code = body["error"].to_s
      description = body["error_description"].to_s
      message = description.presence || "Google STS answered #{status}"
      return ProviderError.new(message, google_code: code.presence || status.to_s) if status >= 500 || code.blank?
      return IssuerUnreachableError.new(message, google_code: code) if description.match?(KEY_FETCH_FAILURE)

      IdentityTokenError.new(message, google_code: code)
    end

    def iam_error(status, body)
      error = body["error"].is_a?(Hash) ? body["error"] : {}
      message = error["message"].presence || "IAM Credentials answered #{status}"
      code = error["status"].presence || status.to_s
      return ConfigurationError.new(message, google_code: code) if message.match?(DISABLED_API) || body.to_s.match?(DISABLED_API)
      return TrustError.new(message, google_code: code) if status == 403 || status == 404
      return ConfigurationError.new(message, google_code: code) if status == 400

      ProviderError.new(message, google_code: code)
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
