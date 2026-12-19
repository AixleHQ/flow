# frozen_string_literal: true

module Linear
  # What a connection's requests carry. An API key is sent as it is, with no
  # scheme. An OAuth grant's access token lasts a day and is renewed with the
  # refresh token. Linear rotates the refresh token on every use and keeps one
  # grant per workspace, so the renewal runs under the Installation's lock and
  # reaches every connection to the workspace.
  class Credential
    SKEW = 5.minutes
    REAUTHORIZE = "Linear no longer accepts this connection's authorization. Reconnect Linear."

    def initialize(integration)
      @integration = integration
    end

    def authorization_headers
      return { "Authorization" => api_key } if api_key_mode?

      { "Authorization" => "Bearer #{access_token}" }
    end

    # The credential was refused: renew it, unless another process already has.
    # An API key cannot be renewed.
    def invalidate!
      raise Trackers::Error.new("Linear rejected this connection's API key", code: "not_authorized") if api_key_mode?

      @used = renew(refused: @used)
    end

    private

    def api_key_mode?
      @integration.settings.to_h["auth_mode"] == "api_key"
    end

    def api_key
      @integration.credentials_data["api_key"].presence ||
        raise(Trackers::Error.new("This connection has no API key", code: "not_configured"))
    end

    def access_token
      data = @integration.credentials_data
      @used = fresh?(data) ? data["access_token"] : renew
    end

    # Another connection to the workspace may hold a newer grant than this one:
    # it is taken before anything is refreshed. A refusal is recorded inside the
    # lock, so a grant stored meanwhile is never marked refused.
    def renew(refused: nil)
      installation = Installation.new(@integration)
      token, refusal = installation.lock do |connections|
        grant = installation.current(connections)
        grant = grant.merge(Oauth.refresh(grant["refresh_token"])) unless fresh?(grant) && grant["access_token"] != refused
        installation.store!(connections, grant)
        [ grant["access_token"], nil ]
      rescue Trackers::Error => e
        raise unless e.code == "not_authorized"

        installation.refused!(connections, grant, e)
        [ nil, e ]
      end
      raise refusal if refusal

      token
    end

    # A grant from before Linear's refresh tokens has no expiry and no refresh token.
    def fresh?(data)
      return false if data["access_token"].blank?
      return data["refresh_token"].blank? if data["expires_at"].blank?

      Time.zone.parse(data["expires_at"]) > SKEW.from_now
    end
  end
end
