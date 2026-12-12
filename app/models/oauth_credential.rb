# frozen_string_literal: true

# One OAuth token set for a given owner identity against one authorization server.
# owner answers "whose identity does the agent act as": Company/Project = shared
# service identity (today's config_item semantics); User = per-user identity.
class OauthCredential < ApplicationRecord
  include Encryptable
  include RefreshLease
  extend Enumerize

  encryption_key :oauth_key
  encrypted_column :encrypted_access_token, :encrypted_refresh_token

  belongs_to :owner, polymorphic: true
  belongs_to :oauth_client
  belongs_to :mcp_server, optional: true
  belongs_to :connected_by, class_name: "User", optional: true

  after_update_commit :resolve_reconnect_notice, if: -> { saved_change_to_status? && active? }

  enumerize :status, in: %i[pending active error revoked],
                     default: :pending, predicates: true, scope: true

  validates :provider, presence: true
  validates :owner_type, inclusion: { in: %w[User Company Project] }

  # Only non-secret account/identity fields from a token response are persisted to
  # the PLAINTEXT metadata column — never id_token or other bearer-capable material
  # (a {access,refresh}_token denylist would still leak an OIDC id_token in cleartext).
  SAFE_METADATA_KEYS = %w[account user organization token_uuid].freeze

  GITHUB_PROVIDER = "github"
  GITLAB_PROVIDER = "gitlab"
  BITBUCKET_PROVIDER = "bitbucket"
  # A person's own Google Workspace account, through their company's client
  # (docs/design/google-personal-connections.md). Not client-bound: the client is the company's, not the deployment's.
  GOOGLE_PROVIDER = "google"

  # Providers whose credential is a person's own account, made against the one OAuth
  # client the deployment is configured with. Only that current client's credentials
  # count (see .on_other_client).
  CLIENT_BOUND_PROVIDERS = [ GITHUB_PROVIDER, GITLAB_PROVIDER, BITBUCKET_PROVIDER ].freeze

  # Where each provider's connection keeps the account's identity in `metadata`, and
  # which of its fields is the login. The provider modules read the key from here.
  IDENTITY_FIELDS = {
    GITHUB_PROVIDER => { metadata_key: "github_user", login: "login" },
    GITLAB_PROVIDER => { metadata_key: "gitlab_user", login: "username" },
    BITBUCKET_PROVIDER => { metadata_key: "bitbucket_user", login: "nickname" },
    GOOGLE_PROVIDER => { metadata_key: "google_user", login: "email" }
  }.freeze

  # Consecutive refresh failures before the credential is escalated to status:error
  # (surfaced as a reconnect badge + notification). Below the threshold it stays
  # :active so the sweep keeps retrying — a transient provider blip self-heals.
  MAX_REFRESH_FAILURES = 3

  # --- Scopes ---
  scope :for_owner,      ->(owner) { where(owner: owner) }
  scope :for_mcp_server, ->(server) { where(mcp_server_id: server.id) }
  # A person's own GitHub connection (their user-to-server grant). A person has at most
  # one live one; a reconnect updates it, a revoked one stays until they disconnect.
  scope :github_connections_of, ->(user) { for_owner(user).where(provider: GITHUB_PROVIDER).on_current_client }
  # GitHub says an account's login can change but its numeric id cannot, so the webhook
  # for a revoked authorization finds credentials by the id stored in `metadata`.
  scope :for_github_user, ->(github_id) {
    where(provider: GITHUB_PROVIDER).where("metadata -> ? ->> 'id' = ?", IDENTITY_FIELDS.dig(GITHUB_PROVIDER, :metadata_key), github_id.to_s)
  }
  # The connection the profile page shows: the latest one, a revoked one included
  # (the page offers to reconnect it).
  def self.latest_github_connection_of(user)
    github_connections_of(user).order(updated_at: :desc).first
  end

  # The connection an agent's token comes from: the latest one that is not revoked.
  def self.live_github_connection_of(user)
    github_connections_of(user).where.not(status: :revoked).order(updated_at: :desc).first
  end

  # A person's own GitLab connection (docs/design/gitlab-user-identity.md §3). Only rows
  # made with the current client count: after GITLAB_ENDPOINT or the client id changes,
  # a credential of the old one is invisible (and lapses).
  scope :gitlab_connections_of, ->(user) { for_owner(user).where(provider: GITLAB_PROVIDER).on_current_client }

  # Credentials of a person's own account that were made with a client other than the one
  # the deployment is configured with now: the issuer or the client id changed (a new
  # GITLAB_ENDPOINT is a change of issuer). They are never refreshed, vended, shown or
  # revoked: they lapse (GitLab design D6). Credentials of other providers are never
  # "other". A provider with no client configured has no current client, so all of its
  # credentials are other.
  scope :on_other_client, -> {
    others = CLIENT_BOUND_PROVIDERS.map do |provider|
      relation = unscoped.where(provider: provider)
      current = Oauth::Providers.current_client_ref(provider)
      next relation unless current

      relation.where.not(oauth_client_id: OauthClient.where(issuer: current[:issuer], client_id: current[:client_id]).select(:id))
    end
    where(id: others.reduce(:or).select(:id))
  }

  scope :on_current_client, -> { where.not(id: on_other_client.select(:id)) }

  # Whether this is a credential made with a client other than the current one.
  def on_other_client?
    return false unless CLIENT_BOUND_PROVIDERS.include?(provider)

    current = Oauth::Providers.current_client_ref(provider)
    current.nil? || oauth_client.issuer != current[:issuer] || oauth_client.client_id != current[:client_id]
  end

  # Everything of a person's own account for a provider, other clients' credentials
  # included: what disconnecting deletes.
  scope :all_connections_of, ->(user, provider) { for_owner(user).where(provider: provider) }

  def self.latest_gitlab_connection_of(user)
    gitlab_connections_of(user).order(updated_at: :desc).first
  end

  def self.live_gitlab_connection_of(user)
    gitlab_connections_of(user).where.not(status: :revoked).order(updated_at: :desc).first
  end

  # A person's own Bitbucket connection (docs/design/bitbucket-user-identity.md §3).
  scope :bitbucket_connections_of, ->(user) { for_owner(user).where(provider: BITBUCKET_PROVIDER).on_current_client }

  def self.latest_bitbucket_connection_of(user)
    bitbucket_connections_of(user).order(updated_at: :desc).first
  end

  def self.live_bitbucket_connection_of(user)
    bitbucket_connections_of(user).where.not(status: :revoked).order(updated_at: :desc).first
  end

  # The account's identity as its provider reported it ({} when none is stored).
  def account_identity
    fields = IDENTITY_FIELDS[provider]
    fields ? metadata.to_h.fetch(fields[:metadata_key], {}) : {}
  end

  def account_login
    fields = IDENTITY_FIELDS[provider]
    fields && account_identity[fields[:login]]
  end

  def account_name
    account_identity["name"]
  end

  def account_avatar_url
    account_identity["avatar_url"]
  end

  # Sweep scope (Phase 2 consumes this; index [:status, :expires_at] backs it).
  #
  # Deliberately NOT filtered to credentials that have a refresh token. One without
  # one cannot be refreshed, but that is exactly the case worth surfacing: an
  # authorization server may issue a token set with no refresh_token at all (Railway
  # does when offline access is not consented to), and while such a row was excluded
  # here it sat :active with a failure count of 0 until its access token quietly
  # lapsed — the owner learned about it from a dead connection, never from us.
  # Oauth::TokenService.fresh records the failure for these, so the ordinary
  # escalation path (status:error + reconnect notification) applies. Once escalated
  # they leave this scope via with_status(:active), so the sweep does not loop on
  # them forever.
  scope :refresh_due, ->(within = 15.minutes) {
    with_status(:active).where(expires_at: ..within.from_now).with_authenticatable_owner
                        .on_current_client
  }
  # A suspended or deleted account's grants are left to lapse rather than kept
  # alive; restoring the account brings them back to the sweep.
  scope :with_authenticatable_owner, -> {
    where.not(owner_type: "User").or(where(owner_type: "User", owner_id: User.authenticatable.select(:id)))
  }

  # --- Encrypted accessors (Encryptable) ---
  # Readers raise Encryptable::DecryptionError on a ciphertext the configured keys
  # cannot open: an unreadable token is a credential that needs reconnecting, not
  # one that silently holds nothing.
  def access_token=(val)
    self.encrypted_access_token = val.present? ? encrypt_secret(val, column: "encrypted_access_token") : nil
  end

  def access_token
    decrypt_secret(encrypted_access_token, column: "encrypted_access_token")
  end

  def refresh_token=(val)
    self.encrypted_refresh_token = val.present? ? encrypt_secret(val, column: "encrypted_refresh_token") : nil
  end

  def refresh_token
    decrypt_secret(encrypted_refresh_token, column: "encrypted_refresh_token")
  end

  # False when a stored token cannot be decrypted with the configured keys — the
  # connection shows as needing a reconnect rather than failing the page.
  def tokens_readable?
    access_token
    refresh_token
    true
  rescue Encryptable::DecryptionError
    false
  end

  # --- Methods the TokenService and callback rely on (pinned; see §9) ---

  # True when the access token is missing or within `skew` of expiry.
  def expired?(skew = 10.minutes)
    return true  if access_token.blank?
    return false if expires_at.nil?          # tokens with no expiry never proactively refresh

    expires_at < skew.from_now
  end

  def refreshable?
    refresh_token.present? && oauth_client.present?
  end

  # Callback (FLOW_ENGINE) upserts here after a code exchange. Idempotent on the
  # unique index; always lands status: :active. token_response keys are strings.
  #
  # `resource` is the MCP server URL the authorization was requested for (RFC
  # 8707); the credential is only ever handed to that origin (#bound_to?).
  #
  # `identity` is the account's identity metadata ({ "github_user" => {...} }) a provider
  # fetched with the new token before this call; it is stored in the same save as the token.
  def self.upsert_from_token!(owner:, oauth_client:, provider:, token_response:, mcp_server: nil, resource: nil,
                              connected_by: nil, identity: nil)
    cred = find_or_initialize_by(
      owner: owner, oauth_client: oauth_client, provider: provider, mcp_server_id: mcp_server&.id
    )
    cred.resource = resource.presence || mcp_server&.url
    cred.connected_by = connected_by if connected_by
    cred.apply_token_response!(token_response, identity)
    cred
  end

  # The credential a server uses for `owner`: the newest live one issued for the
  # server's current origin. Every reader — token injection, the session-start
  # preflight and refresh, the status badge — picks through here.
  def self.current_for(server:, owner:)
    return nil if owner.nil?

    for_mcp_server(server).for_owner(owner).where.not(status: :revoked).order(updated_at: :desc)
                          .detect { |cred| cred.bound_to?(server) }
  end

  # A token issued for one MCP origin is never sent to another: a server whose
  # URL moved elsewhere has to be connected again. A credential with no recorded
  # resource was written by code from before the binding, for the URL the server
  # had then — the move itself would have deleted it — so it is bound now.
  def bound_to?(server)
    if resource.nil?
      update_column(:resource, server.url) if persisted?
      return true
    end

    MCPServer.origin_of(resource) == MCPServer.origin_of(server.url)
  end

  # Persist a token/refresh response (from exchange OR refresh). Never wipes an
  # existing refresh_token when the response omits one (rotation: providers may
  # return only a new access token). Sets status: :active, clears refresh_error.
  def apply_token_response!(resp, identity = nil)
    self.access_token  = resp["access_token"]
    self.refresh_token = resp["refresh_token"] if resp["refresh_token"].present?
    self.token_type    = resp["token_type"].presence || "Bearer"
    self.scopes        = resp["scope"] if resp.key?("scope")
    self.expires_at    = resp["expires_in"].present? ? Time.current + resp["expires_in"].to_i.seconds : nil
    self.metadata      = (metadata || {}).merge(resp.slice(*SAFE_METADATA_KEYS)).merge(identity.to_h)
    self.status        = :active
    self.refresh_error = nil
    self.refresh_failure_count = 0        # success resets the consecutive-failure streak
    self.last_refreshed_at = Time.current
    save!
  end

  # Record a failed refresh. Increments the consecutive-failure counter and only
  # escalates to status:error once MAX_REFRESH_FAILURES is reached, so a transient
  # blip keeps the credential usable and the sweep retries. On the escalation edge
  # it notifies the owner (reconnect) and returns true.
  def mark_refresh_error!(message)
    self.refresh_failure_count = refresh_failure_count.to_i + 1
    self.refresh_error = message.to_s.truncate(500)
    self.status = :error if refresh_failure_count >= MAX_REFRESH_FAILURES
    save!

    crossed = saved_change_to_status? && error?
    notify_refresh_failure if crossed
    crossed
  end

  private

  # Notify the owner to reconnect when the credential is first escalated to error.
  # Only per-user (User owner) credentials have a single addressable person; shared
  # (Company/Project) credentials rely on the status badge surfaced in the UI.
  def notify_refresh_failure
    return unless owner.is_a?(User) && owner.email.present?

    OauthMailer.refresh_failed(self).deliver_later
    announce_reconnect
  end

  # A connection outside any workspace (no MCP server, or an internal one) has no Inbox to go to.
  def announce_reconnect
    company = Company.find_by(id: mcp_server&.company_id)
    return unless company

    Notifications.publish("oauth_credential.needs_reconnect", subject: self, company: company,
                                                              project: Project.find_by(id: mcp_server.project_id))
  end

  def resolve_reconnect_notice
    Notifications.resolve("oauth_credential.needs_reconnect", subject: self, resolution: "reconnected")
  end
end
