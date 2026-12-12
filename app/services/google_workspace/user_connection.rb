# frozen_string_literal: true

module GoogleWorkspace
  # A person's own Google Workspace account, connected through their company's client
  # and stored as an OauthCredential owned by the person
  # (docs/design/google-personal-connections.md §2, §5). One per person per company.
  module UserConnection
    PROVIDER = OauthCredential::GOOGLE_PROVIDER
    LABEL = "Google"
    ISSUERS = [ "https://accounts.google.com", "accounts.google.com" ].freeze

    module_function

    def configured?(company = nil)
      GoogleWorkspace.personal_connections?(company)
    end

    # The person's connection on the company's current client, a revoked one included, or nil.
    def latest_connection_of(user, company = nil)
      connections_of(user, company).order(updated_at: :desc).first
    end

    def live_connection_of(user, company)
      connections_of(user, company).where.not(status: :revoked).order(updated_at: :desc).first
    end

    def connections_of(user, company)
      client = GoogleWorkspace.client_for(company)
      return OauthCredential.none unless client

      OauthCredential.for_owner(user).where(provider: PROVIDER, oauth_client_id: client.id)
    end

    # What the authorization request carries besides the engine's own parameters.
    # `prompt=consent`: Google returns a refresh token only on a first consent, and a
    # reconnect must get one too.
    def authorize_params(user)
      domain = user.email.to_s.split("@", 2).last
      { access_type: "offline", prompt: "consent", include_granted_scopes: "true", login_hint: user.email,
        hd: domain }.compact
    end

    # Called by the OAuth callback before anything is stored: the identity from the ID
    # token Google returned with the tokens, which must be the person's own address. The
    # token came straight from Google's token endpoint over TLS, which OIDC Core §3.1.3.7
    # accepts in place of checking its signature; the claims are still checked.
    def fetch_identity(token_response, owner, client)
      claims = id_token_claims(token_response["id_token"])
      check_claims!(claims, client)
      email = claims["email"].to_s
      unless owner.is_a?(User) && email.casecmp?(owner.email.to_s)
        raise ::Oauth::Refusal, "Connect the Google account you use for Aixle Flow (#{owner.try(:email)}). " \
                                "#{email.presence || 'That account'} is not yours here."
      end

      { "sub" => claims["sub"].to_s, "email" => email.downcase, "hd" => claims["hd"].to_s,
        "fetched_at" => Time.current.iso8601 }
    end

    def identity_for(credential) = credential.account_identity

    # Revokes the grant at Google (best effort), deletes the credential and the
    # person's Google consents in the company's projects.
    def disconnect!(user, company = nil)
      connections_of(user, company).find_each { |credential| end_connection!(credential) }
    end

    def end_connection!(credential)
      revoke_grant(credential)
      company_id = credential.oauth_client.integration&.company_id
      if company_id && credential.owner_type == "User"
        ActAsConsent.where(user_id: credential.owner_id, provider: PROVIDER, company_id: company_id).delete_all
      end
      credential.destroy!
    end

    # Every connection the person made through the company's client: a membership that
    # ends takes them with it (§7).
    def drop_for_membership!(user_id:, company_id:)
      client = GoogleWorkspace.client_for(Company.find_by(id: company_id))
      return unless client

      client.oauth_credentials.where(owner_type: "User", owner_id: user_id, provider: PROVIDER)
            .find_each { |credential| end_connection!(credential) }
    end

    def revoke_grant(credential)
      ::Oauth::TokenService.revoke!(credential)
    rescue ::Oauth::RevocationError, Encryptable::DecryptionError => e
      Rails.logger.warn("[GoogleWorkspace::UserConnection] could not revoke the grant: #{e.class}")
    end

    def id_token_claims(id_token)
      raise ::Oauth::TokenExchangeError, "google returned no id_token" if id_token.blank?

      JWT.decode(id_token, nil, false).first
    rescue JWT::DecodeError
      raise ::Oauth::TokenExchangeError, "google id_token unreadable"
    end

    def check_claims!(claims, client)
      raise ::Oauth::TokenExchangeError, "id_token issuer" unless ISSUERS.include?(claims["iss"])
      raise ::Oauth::TokenExchangeError, "id_token audience" unless Array(claims["aud"]).include?(client.client_id)
      raise ::Oauth::TokenExchangeError, "id_token expired" unless claims["exp"].to_i > Time.current.to_i
      raise ::Oauth::Refusal, "Google did not confirm this account's address." unless claims["email_verified"] == true
      return if claims["hd"].present? && claims["email"].to_s.downcase.end_with?("@#{claims['hd'].to_s.downcase}")

      raise ::Oauth::Refusal, "Only a Google Workspace account of your company's domain can be connected."
    end
  end
end
