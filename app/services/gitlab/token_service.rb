# frozen_string_literal: true

module Gitlab
  class TokenService
    class ConfigurationError < StandardError; end
    class AuthenticationError < StandardError; end
    # GitLab could not be asked at all: it is unreachable, or GITLAB_ENDPOINT
    # does not point at a GitLab API. Nothing is known about the token.
    class ConnectionError < StandardError; end

    NETWORK_ERRORS = [
      SocketError, SystemCallError, Timeout::Error, IOError, OpenSSL::SSL::SSLError, HTTParty::Error, URI::Error
    ].freeze

    def initialize(integration)
      @integration = integration
    end

    # The gem answers a 429 by sleeping Retry-After seconds, as many seconds as GitLab
    # names, up to twice, with no ceiling, and Http::Deadline cannot cut a sleep. In a
    # web request or an agent's tool call one try is all it makes (`ratelimit_retries`
    # counts the first try).
    def self.http_options
      options = { open_timeout: AppConfig.open_timeout, read_timeout: AppConfig.read_timeout,
                  connection_adapter: Http::Deadline::HttpartyAdapter }
      options[:ratelimit_retries] = 1 if Http::RetryWait.bounded? || Current.provider_deadline
      options
    end

    def client
      ::Gitlab.client(endpoint: gitlab_endpoint, private_token: personal_access_token, httparty: self.class.http_options)
    end

    def verify_token
      user = client.user
      { id: user.id, username: user.username, name: user.name, email: user.email }
    rescue ::Gitlab::Error::Unauthorized
      raise AuthenticationError, "GitLab rejected this token. It is mistyped, expired or revoked."
    rescue ::Gitlab::Error::Forbidden
      raise AuthenticationError, "GitLab refused this token. Create one with the api scope."
    rescue ::Gitlab::Error::TooManyRequests
      raise ConnectionError, "GitLab is rate limiting this connection. Try again in a minute."
    rescue ::Gitlab::Error::InternalServerError, ::Gitlab::Error::BadGateway, ::Gitlab::Error::ServiceUnavailable,
           ::Gitlab::Error::ConnectionTimedOut
      raise ConnectionError, "GitLab did not answer. Try again in a minute."
    rescue ::Gitlab::Error::Error
      raise ConnectionError, "#{gitlab_endpoint} did not answer as a GitLab API. " \
                             "The operator should check GITLAB_ENDPOINT, which ends in /api/v4."
    rescue *NETWORK_ERRORS => e
      raise ConnectionError, "Could not reach GitLab at #{gitlab_endpoint} (#{e.class.name.demodulize})."
    end

    private

    def personal_access_token
      @integration.credentials_data["personal_access_token"] ||
        raise(ConfigurationError, "GitLab personal_access_token not configured")
    end

    def gitlab_endpoint
      Settings.gitlab.endpoint.presence || "https://gitlab.com/api/v4"
    end
  end
end
