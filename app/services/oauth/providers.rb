# frozen_string_literal: true

module Oauth
  # Registry of known OAuth providers (Phase 1: Sentry, Railway). Authorization/
  # token endpoints and default scopes are STATIC (hard-coded, trusted) or named by
  # an `endpoints` callable of the deployment's own config; only the per-deployment
  # client id and secret come from the entry's `oauth_app` callable. #client_for
  # reconciles (find-or-update) a `source: "static"` OauthClient row from that
  # config so the rest of the flow can treat every provider uniformly.
  #
  # SECURITY: endpoints come from this trusted table, never from user input, so
  # the token/authorize hosts cannot be attacker-steered in Phase 1 (SSRF surface
  # opens only with DCR in Phase 3).
  module Providers
    # NOTE: the authorization/token endpoints below are the documented public
    # endpoints; confirm them against each provider's live OAuth app before
    # enabling in production. Providers stay inert until client_id is set, so a
    # wrong endpoint only surfaces at connect time, never at boot. Scopes are
    # space-separated per OAuth 2.1.
    REGISTRY = {
      "sentry" => {
        issuer: "https://sentry.io",
        authorization_endpoint: "https://sentry.io/oauth/authorize/",
        token_endpoint: "https://sentry.io/oauth/token/",
        scopes: "org:read project:read event:read",
        oauth_app: -> { app_from_settings(:sentry_oauth) }
      },
      "railway" => {
        issuer: "https://railway.app",
        authorization_endpoint: "https://railway.app/oauth/authorize",
        token_endpoint: "https://backboard.railway.app/oauth/token",
        scopes: "read",
        oauth_app: -> { app_from_settings(:railway_oauth) }
      },
      # The GitHub App's user OAuth flow (docs/design/github-user-identity.md §4.1).
      # A GitHub App takes its permissions from the App, so no scopes are requested.
      # A connection is a person's own account: only a User may own one.
      # GitHub names itself `https://github.com/login/oauth` in the `iss` of the
      # authorization response (RFC 9207), not `https://github.com`; the callback
      # compares the two, so the issuer must be that value.
      "github" => {
        issuer: "https://github.com/login/oauth",
        authorization_endpoint: "https://github.com/login/oauth/authorize",
        token_endpoint: "https://github.com/login/oauth/access_token",
        scopes: "",
        oauth_app: -> { app_from_settings(:github) },
        owner_types: %w[User],
        fetch_identity: ->(response, _owner, _client) { Github::UserConnection.fetch_identity(response["access_token"]) }
      },
      # A person's own GitLab account, through the deployment's GitLab OAuth app
      # (docs/design/gitlab-user-identity.md §2.2). The endpoints and the issuer follow
      # GITLAB_ENDPOINT, so `endpoints` supplies them (the revocation endpoint too, which
      # the engine posts to when the person disconnects); the client id and secret are
      # the GitLab app's. The operator's host is trusted for the token call (a
      # self-managed GitLab is often on a private network).
      "gitlab" => {
        endpoints: -> { Gitlab::UserConnection.endpoints },
        scopes: "api",
        oauth_app: -> {
          { client_id: Gitlab::AppConfig.oauth_client_id, client_secret: Gitlab::AppConfig.oauth_client_secret }
        },
        owner_types: %w[User],
        fetch_identity: ->(response, _owner, _client) { Gitlab::UserConnection.fetch_identity(response["access_token"]) },
        trust_endpoint_host: true
      },
      # A person's own Bitbucket Cloud account, through the deployment's OAuth client
      # (docs/design/bitbucket-user-identity.md §2.3). Cloud only, so the hosts are fixed.
      # The client scopes are set on the client itself and cannot be narrowed per grant,
      # so none is requested. Bitbucket authenticates the client with HTTP Basic, and
      # offers no revocation endpoint.
      "bitbucket" => {
        issuer: Bitbucket::AppConfig::WEB_HOST,
        authorization_endpoint: "#{Bitbucket::AppConfig::WEB_HOST}/site/oauth2/authorize",
        token_endpoint: "#{Bitbucket::AppConfig::WEB_HOST}/site/oauth2/access_token",
        scopes: "",
        oauth_app: -> {
          { client_id: Bitbucket::AppConfig.oauth_client_id, client_secret: Bitbucket::AppConfig.oauth_client_secret }
        },
        owner_types: %w[User],
        client_auth: :basic,
        fetch_identity: ->(response, _owner, _client) {
          Bitbucket::UserConnection.fetch_identity(response["access_token"])
        }
      },
      # A person's own Google Workspace account, through their company's own client
      # (docs/design/google-personal-connections.md §5): the client comes from the company,
      # the scopes from the person's picks among those the company allows. Revoking the
      # refresh token ends the access tokens made from it too; an access token may have expired.
      "google" => {
        issuer: GoogleWorkspace::ISSUER,
        authorization_endpoint: GoogleWorkspace::AUTHORIZATION_ENDPOINT,
        token_endpoint: GoogleWorkspace::TOKEN_ENDPOINT,
        revocation_endpoint: GoogleWorkspace::REVOCATION_ENDPOINT,
        owner_types: %w[User],
        company_client: ->(company) {
          GoogleWorkspace.client_for(company) if GoogleWorkspace.personal_connections?(company)
        },
        scope_for: ->(company, params) { GoogleWorkspace.scopes_for(company, params[:presets]).join(" ") },
        authorize_params: ->(user) { GoogleWorkspace::UserConnection.authorize_params(user) },
        revoke_token: :refresh_token,
        fetch_identity: ->(response, owner, client) {
          GoogleWorkspace::UserConnection.fetch_identity(response, owner, client)
        }
      }
    }.freeze

    module_function

    def known?(provider)
      REGISTRY.key?(provider.to_s)
    end

    # The registry entry, with the endpoints its resolver names (if any) merged in.
    def config(provider)
      entry = REGISTRY.fetch(provider.to_s)
      resolver = entry[:endpoints]
      resolver ? entry.merge(resolver.call) : entry
    end

    # How the client authenticates at the token endpoint: `:post` (client_id and
    # client_secret in the form body, the default) or `:basic` (RFC 6749 §2.3.1, HTTP
    # Basic, with nothing of the client in the body).
    def client_auth(provider)
      REGISTRY.dig(provider.to_s, :client_auth) || :post
    end

    # Hosts the token call may reach although they resolve privately: the operator's
    # own host, for a provider whose entry says so. Empty for every other provider
    # (and for an MCP one, which is not in the registry).
    def trusted_hosts(provider)
      return [] unless known?(provider)

      cfg = config(provider)
      return [] unless cfg[:trust_endpoint_host]

      host = URI.parse(cfg[:token_endpoint].to_s).host.to_s.downcase
      host.empty? ? [] : [ host ]
    rescue URI::InvalidURIError
      []
    end

    def provider_names
      REGISTRY.keys
    end

    # Whether `owner` may hold a connection to this provider. Providers that do not
    # restrict it (Sentry, Railway) take any owner the controller already authorized.
    def owner_allowed?(provider, owner)
      allowed = REGISTRY.dig(provider.to_s, :owner_types)
      allowed.nil? || allowed.include?(owner.class.name)
    end

    # The account's identity for a person's own connection, read from the token response
    # BEFORE the credential is stored: { metadata_key => identity }, to be stored with the
    # token in one save. nil for a provider with no such hook (Sentry, Railway, MCP
    # servers). Raises Oauth::TokenExchangeError when the identity cannot be fetched, or
    # Oauth::Refusal when it is not one the owner may connect, which fails the connection
    # with nothing stored and the previous credential untouched.
    def fetch_identity(provider, token_response, owner:, client:)
      hook = REGISTRY.dig(provider.to_s, :fetch_identity)
      return unless hook

      { OauthCredential::IDENTITY_FIELDS.fetch(provider.to_s).fetch(:metadata_key) =>
          hook.call(token_response, owner, client) }
    end

    # Whether the provider's client belongs to a company rather than to the deployment.
    def company_client?(provider)
      REGISTRY.dig(provider.to_s, :company_client).present?
    end

    # The scope to ask for: the entry's own resolver over the request (the person's
    # picks), or the client's fixed scopes.
    def scope_for(provider, client, company:, params:)
      resolver = REGISTRY.dig(provider.to_s, :scope_for)
      resolver ? resolver.call(company, params) : client.scopes
    end

    # Parameters the provider's authorization request carries besides the engine's own.
    def authorize_params(provider, user)
      hook = REGISTRY.dig(provider.to_s, :authorize_params)
      hook ? hook.call(user) : {}
    end

    # The token RFC 7009 revocation sends: the access token, or the refresh token for a
    # provider whose entry says so (falling back to the access token when there is none).
    def revocation_token(credential)
      if REGISTRY.dig(credential.provider.to_s, :revoke_token) == :refresh_token
        credential.refresh_token.presence || credential.access_token
      else
        credential.access_token
      end
    end

    # The issuer and client id the deployment is configured with now for a static
    # provider, or nil when it has no client id. Reads the settings only: it creates no
    # OauthClient row (#client_for does).
    def current_client_ref(provider)
      cfg = config(provider)
      client_id = cfg.fetch(:oauth_app).call[:client_id].presence
      client_id && { issuer: cfg[:issuer], client_id: client_id }
    end

    # Reconcile and return the OauthClient for a static provider.
    #
    # Raises KeyError for an unknown provider (programmer error — guard with
    # #known? first). Raises Oauth::MissingClientConfig when the provider is known
    # but Settings has no client_id (the operator has not configured it) — callers
    # translate this into a user-facing "not configured" message, never a 500.
    def client_for(provider, company: nil)
      cfg = config(provider)
      if (resolver = cfg[:company_client])
        return resolver.call(company) || raise(Oauth::MissingClientConfig, provider.to_s)
      end

      app = cfg.fetch(:oauth_app).call
      client_id = app[:client_id].presence
      raise Oauth::MissingClientConfig, provider.to_s if client_id.blank?

      client = OauthClient.find_or_initialize_by(issuer: cfg[:issuer], client_id: client_id)
      client.authorization_endpoint = cfg[:authorization_endpoint]
      client.token_endpoint = cfg[:token_endpoint]
      client.scopes = cfg[:scopes]
      client.source = "static"
      secret = app[:client_secret].presence
      client.client_secret = secret if secret
      client.save!
      client
    end

    # The client id and secret in a Settings block. The `config` gem returns nil for a
    # missing top-level key; the rescue guards a deployment that opts into
    # fail-on-missing so an unconfigured provider still degrades to nil values.
    def app_from_settings(settings_key)
      settings = begin
        Settings.public_send(settings_key)
      rescue NoMethodError, KeyError
        nil
      end
      return { client_id: nil, client_secret: nil } unless settings

      { client_id: settings.client_id, client_secret: settings.respond_to?(:client_secret) ? settings.client_secret : nil }
    end
  end
end
