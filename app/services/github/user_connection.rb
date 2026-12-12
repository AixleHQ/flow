# frozen_string_literal: true

module Github
  # A user's own GitHub account, connected through the App's user OAuth flow and
  # stored as an OauthCredential owned by the user
  # (docs/design/github-user-identity.md §2.1, §4.1).
  module UserConnection
    PROVIDER = OauthCredential::GITHUB_PROVIDER
    LABEL = "GitHub"
    IDENTITY_TTL = 24.hours

    module_function

    # Where this account's identity sits in the credential's metadata (the model owns it).
    def metadata_key
      OauthCredential::IDENTITY_FIELDS.dig(PROVIDER, :metadata_key)
    end

    def configured?(_company = nil)
      Settings.github.client_id.present? && Settings.github.client_secret.present?
    end

    # Called by the OAuth callback with the new access token, before the credential is
    # stored: the identity to store with it. A failed lookup fails the connection, so
    # nothing is stored and a previous credential stays as it was.
    def fetch_identity(access_token)
      build_identity(UserTokenService.new.user(access_token))
    rescue UserTokenService::Error
      raise Oauth::TokenExchangeError, "github identity unavailable"
    end

    # { "id", "login", "name", "avatar_url" } for a connected credential. Refetched
    # when older than IDENTITY_TTL so a renamed account does not commit under its old login.
    def identity_for(credential)
      stored = credential.metadata.to_h[metadata_key]
      fetched_at = stored && Time.zone.parse(stored["fetched_at"].to_s)
      return stored if stored && fetched_at && fetched_at > IDENTITY_TTL.ago

      store_identity!(credential, UserTokenService.new.user(credential.access_token))
    rescue UserTokenService::Error
      stored
    end

    # The person's connection, a revoked one included, or nil.
    def latest_connection_of(user, _company = nil)
      OauthCredential.latest_github_connection_of(user)
    end

    # Every credential of the person goes, the current client's and any other's. Only a
    # current one is revoked at GitHub: another client's token cannot be revoked with
    # this client's credentials.
    def disconnect!(user, _company = nil)
      OauthCredential.github_connections_of(user).each do |credential|
        revoke_grant(credential)
        credential.destroy!
      end
      OauthCredential.all_connections_of(user, PROVIDER).destroy_all
      ActAsConsent.where(user_id: user.id, provider: PROVIDER).delete_all
    end

    def build_identity(profile)
      {
        "id" => profile[:id], "login" => profile[:login], "name" => profile[:name],
        "avatar_url" => profile[:avatar_url], "fetched_at" => Time.current.iso8601
      }
    end

    def store_identity!(credential, profile)
      identity = build_identity(profile)
      credential.update!(metadata: credential.metadata.to_h.merge(metadata_key => identity))
      identity
    end

    def revoke_grant(credential)
      UserTokenService.new.revoke_grant(credential.access_token)
    rescue UserTokenService::Error, Encryptable::DecryptionError => e
      Rails.logger.warn("[Github::UserConnection] could not revoke the grant: #{e.class}")
    end
  end
end
