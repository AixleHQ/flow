# frozen_string_literal: true

# AgentCredential - Stores encrypted authentication artifacts for agents
class AgentCredential < ApplicationRecord
  include Encryptable
  include RefreshLease

  encryption_key :credentials_key
  encrypted_column :encrypted_config_data
  extend Enumerize

  belongs_to :user
  # Credentials are per (user, company): the same person authenticates a separate
  # agent account per company so vendor spend is billed to the company that
  # incurred it, never pooled across tenants.
  belongs_to :company, optional: true
  # An agency's person holds one credential per runtime for every client they work
  # in (docs/design/agency-partners.md §6.6): referenced, never copied, because a
  # login's refresh token rotates and a copy would be revoked by the first refresh.
  belongs_to :agency, optional: true

  enumerize :status, in: %i[active error], default: :active, predicates: true

  MAX_REFRESH_FAILURES = 3

  # How much token life a session is guaranteed at launch. Sessions routinely run
  # as long as the token itself lives, so a container handed a token with minutes
  # left dies mid-run on an opaque 401. Anything below this is refreshed before the
  # token is written into the container — see #refresh_if_expiring!.
  SESSION_REFRESH_THRESHOLD = 60.minutes

  # Validations
  validates :agent_type, presence: true, inclusion: {
    in: CompanyMembership::AVAILABLE_AGENTS,
    message: "%{value} is not a valid agent type"
  }
  validates :agent_type, uniqueness: { scope: %i[user_id company_id] }, if: :company_id?
  validates :agent_type, uniqueness: { scope: %i[user_id agency_id] }, if: :agency_id?
  validate :exactly_one_owner
  validate :owner_is_a_member_of_the_company
  validate :owner_is_on_the_agency_staff
  validates :encrypted_config_data, presence: true

  # Scope helper: this company's credentials only.
  scope :for_company, ->(company) { where(company: company) }

  # The credentials a member runs on in their company: the company's own for a
  # direct member, their agency's for an agency's person. Every pick of a
  # credential for a (user, company) goes through here or #usable_in. A revoked
  # agency row keeps its agency_id, so the agency's credential is usable only
  # while the row is active.
  scope :usable_by, lambda { |membership|
    next none if membership.nil?

    if membership.agency_id
      next none unless membership.active?

      where(user_id: membership.user_id, agency_id: membership.agency_id)
    else
      where(user_id: membership.user_id, company_id: membership.company_id)
    end
  }

  # Every member's usable credentials in one company, for the pickers that ask
  # about many people at once.
  scope :usable_in, lambda { |company_id|
    where(<<~SQL.squish, company_id: company_id)
      EXISTS (SELECT 1 FROM company_memberships cm
              WHERE cm.company_id = :company_id AND cm.user_id = agent_credentials.user_id
                AND ((cm.agency_id IS NULL AND agent_credentials.company_id = cm.company_id)
                  OR (cm.agency_id IS NOT NULL AND cm.state = 'active'
                      AND agent_credentials.agency_id = cm.agency_id)))
    SQL
  }

  def self.usable_for(user_id, company_id)
    return none if user_id.blank? || company_id.blank?

    usable_by(CompanyMembership.find_by(user_id: user_id, company_id: company_id))
  end

  # Where a credential written for `user_id` acting in `company_id` is stored.
  def self.owner_for(user_id, company_id)
    agency_id = CompanyMembership.where(user_id: user_id, company_id: company_id).pick(:agency_id)
    agency_id ? { agency_id: agency_id } : { company_id: company_id }
  end

  def owner_attributes = agency_id ? { agency_id: agency_id } : { company_id: company_id }

  # Callbacks
  after_create :join_runtime_order
  # Bust the cached model list whenever the stored auth data changes (re-auth or a
  # refreshed token) or the record is removed, so the profile select never serves
  # models fetched with a stale token. See User#fetch_or_cache_agent_models.
  after_save :invalidate_models_cache, if: :saved_change_to_encrypted_config_data?
  after_destroy :invalidate_models_cache
  # Keep expires_at in sync with the token material in config_data so the `.active`
  # scope and the proactive token-refresh sweep have a real expiry to read. Only
  # recompute when the encrypted blob actually changes — a bare touch(:last_used_at)
  # or metadata-only save leaves the token untouched. See #sync_expires_at.
  before_save :sync_expires_at, if: :will_save_change_to_encrypted_config_data?
  before_save :retire_replaced_refresh_tokens, if: :will_save_change_to_encrypted_config_data?
  after_commit :fan_out_rotation, on: %i[create update], if: :rotation_to_fan_out?
  after_update_commit :resolve_login_notice, if: -> { saved_change_to_status? && active? }

  broadcasts_to :user

  # How long a refresh token we replaced still buys the current one through the refresh
  # broker. A container lives at most a day (TerminalSession::WORKFLOW_TIMEOUT), so it
  # cannot hold a token older than that.
  RETIRED_REFRESH_TOKEN_TTL = TerminalSession::WORKFLOW_TIMEOUT.seconds + 1.hour
  MAX_RETIRED_REFRESH_TOKENS = 50

  def self.refresh_token_digest(token)
    OpenSSL::Digest::SHA256.hexdigest(token.to_s)
  end

  # Every write that replaces a refresh token hands the new grant to the live containers
  # still holding the old one (Workflows::AgentCredentialFanOutWorkflow). The writer says
  # which session it is acting for, so that session is not handed what it already has.
  def self.rotating_for_session(session_id, &)
    with_fan_out(session_id ? { origin_session_id: session_id } : nil, &)
  end

  # For a writer that delivers to the holders itself (the refresh sweep).
  def self.delivering_inline(&)
    with_fan_out(:inline, &)
  end

  def self.with_fan_out(mode)
    previous = ActiveSupport::IsolatedExecutionState[:agent_credential_fan_out]
    ActiveSupport::IsolatedExecutionState[:agent_credential_fan_out] = mode
    yield
  ensure
    ActiveSupport::IsolatedExecutionState[:agent_credential_fan_out] = previous
  end
  private_class_method :with_fan_out

  # Agent types this platform can renew server-side, derived from each adapter's declared
  # lifecycle (BaseAdapter#credential_lifecycle) rather than maintained by hand — a list
  # and an implementation kept in sync by editing habits is how a runtime ships with one
  # and not the other.
  def self.refreshable_agent_types
    @refreshable_agent_types ||= AgentCredentialsService::ADAPTERS.filter_map do |agent_type, adapter_class|
      agent_type if adapter_class.new.credential_lifecycle[:refresh] == :server
    end.freeze
  end

  # Agent types whose credentials carry an expiry by construction, so a NULL `expires_at`
  # is a gap in our own bookkeeping rather than a fact about the token.
  def self.token_expiry_agent_types
    @token_expiry_agent_types ||= AgentCredentialsService::ADAPTERS.filter_map do |agent_type, adapter_class|
      agent_type if adapter_class.new.credential_lifecycle[:expiry] == :token
    end.freeze
  end

  # Scopes
  scope :for_agent, ->(agent_type) { where(agent_type: agent_type) }
  scope :not_expired, -> { where("expires_at IS NULL OR expires_at > ?", Time.current) }
  scope :refreshable, -> { where(agent_type: refreshable_agent_types) }
  # Credentials whose token expires within `within` (drives the refresh sweep), plus the
  # ones whose expiry was never derived at all.
  #
  # A NULL expiry means one of two different things. For a runtime whose credential
  # genuinely carries no expiry — an API key — it is the truth, and such a row must never
  # be swept. For a runtime that declares `expiry: :token` it cannot be the truth: the
  # token has an expiry by construction, so a NULL says nobody ever wrote the column, and
  # the row sits outside the sweep however dead it is. That is the population behind the
  # Cursor credentials that stayed `active` with a token months past its end, running
  # sessions that finished green having authenticated with nothing.
  #
  # Selecting them lets the refresh settle which it is: it either succeeds — and
  # `sync_expires_at` fills the column in on the way through, so the row is never
  # undetermined again — or it is rejected, and the credential is condemned on evidence
  # rather than on suspicion.
  scope :refresh_due, ->(within = 60.minutes) {
    undetermined = arel_table[:expires_at].eq(nil)
                                          .and(arel_table[:agent_type].in(token_expiry_agent_types))
    where(status: :active).where(arel_table[:expires_at].lteq(within.from_now).or(undetermined))
      .where(user_id: User.authenticatable.select(:id)) # a suspended or deleted account's logins lapse
  }
  # Credentials no live container currently holds.
  #
  # Launching a session writes the token blocks into the container, so the CLI in
  # there becomes a second holder of the same single-use refresh token — and it
  # rotates that grant whenever it renews. A sweep that refreshes the copy we still
  # hold then replays a token the server has already rotated out, which the token
  # endpoint answers with invalid_grant and, under OAuth reuse detection, can revoke
  # the whole family. Leave those to the container: session cleanup merges the
  # rotated blocks back (see AgentSessionStrategy#persist_refreshed_credentials).
  # The other half of without_live_session: credentials a live container does hold. The
  # sweep treats them separately — it can still refresh them, but only by handing the
  # result to the holders (Agents::CredentialDelivery).
  scope :with_live_session, -> { where(held_by_live_sessions.arel.exists) }
  scope :without_live_session, -> { where.not(held_by_live_sessions.arel.exists) }

  # An agency credential is held by its person's sessions in every client of the agency.
  def self.held_by_live_sessions
    TerminalSession.active
                   .where("terminal_sessions.user_id = agent_credentials.user_id")
                   .where("terminal_sessions.agent_type = agent_credentials.agent_type")
                   .where(<<~SQL.squish)
                     terminal_sessions.company_id = agent_credentials.company_id
                     OR EXISTS (SELECT 1 FROM company_memberships cm
                                WHERE cm.company_id = terminal_sessions.company_id
                                  AND cm.user_id = terminal_sessions.user_id
                                  AND cm.agency_id = agent_credentials.agency_id)
                   SQL
  end

  # Whether a refresh result means the credential is now unusable. The adapter says
  # so itself when it can tell an add-on block apart from the base login; the
  # invalid_grant text is the fallback for single-block agents, where any rejected
  # grant is terminal.
  def self.permanent_failure?(result)
    result.fetch(:permanent) { result[:detail].to_s.include?("invalid_grant") }
  end

  # Whether only the owner signing in again can repair a failed refresh: the vendor
  # refused the grant or ended the session. Every permanent failure is one, and so is a
  # refused add-on block (Claude's designOauth), which is not permanent only because the
  # base login still works.
  def self.sign_in_required?(result)
    result.fetch(:sign_in_required) { permanent_failure?(result) }
  end

  # A renewal that did not happen. Raised into the error reporter, never at the caller:
  # the caller gets the adapter's result Hash and decides what the failure means for it.
  class RefreshFailed < StandardError
    attr_reader :credential, :source

    def initialize(credential, source:, detail:)
      @credential = credential
      @source = source
      super("#{credential.agent_type} credential refresh failed (#{source}): #{detail}")
    end
  end

  REFRESH_ERROR_SOURCE = "agent_credential.refresh"

  class PreflightError < StandardError
    NO_CREDENTIALS = "No agent credentials. Connect an agent in Profile settings to run workflows."

    attr_reader :credential

    # `reason: :unreadable` — the stored login cannot be decrypted with this
    # server's keys; signing in again stores a fresh one.
    # No credential means no row at all; `agent_type:` then names the one agent
    # missing for a member who holds a login for some other agent here.
    def initialize(credential = nil, reason: :expired, agent_type: nil, message: nil)
      @credential = credential
      super(message || (credential ? broken_message(credential, reason) : missing_message(agent_type)))
    end

    private

    def broken_message(credential, reason)
      problem = reason == :unreadable ? "can't be read on this server" : "has expired"
      "Your #{credential.agent_type.titleize} login #{problem}. Go to profile settings and sign in again."
    end

    def missing_message(agent_type)
      return NO_CREDENTIALS if agent_type.nil?

      "No #{agent_type.titleize} login. Connect it in Profile settings to run this."
    end
  end

  # A workflow step got a worker on a login that a run already stopped on its provider's
  # quota (QuotaHold): SessionService.revalidate_admission! refuses it before the container
  # starts, and the step reads the refusal on its session as a quota stop.
  class QuotaHeld < StandardError
    MESSAGE = /account limit reached: .+'s account is on hold until \d{4}-\d{2}-\d{2} \d{2}:\d{2} UTC/

    attr_reader :credential

    def self.message?(text) = MESSAGE.match?(text.to_s)

    def initialize(credential)
      @credential = credential
      owner = credential.user&.name.presence || "its owner"
      super("#{AgentRuntime.label_for(credential.agent_type)} account limit reached: #{owner}'s account is on hold " \
            "until #{credential.quota_exhausted_until.utc.strftime('%Y-%m-%d %H:%M UTC')}. If its limit was raised, " \
            "signing in to it again in Profile settings lifts the hold.")
    end
  end

  # The session asks for a model the login's account does not offer, on a CLI that would
  # quietly run its default model instead (Agents::BaseAdapter#runs_default_model_for_unknown?).
  class ModelUnavailable < PreflightError
    def initialize(credential, model, offered)
      text = "#{AgentRuntime.fetch(credential.agent_type).label} does not offer the model #{model} on this account"
      text += " (it offers #{offered.join(', ')})" if offered.any?
      super(credential, message: "#{text}. Choose another model.")
    end
  end

  # The admin page lists every credential, including one this server's keys cannot read.
  def login_blocks
    config_keys.join(", ")
  rescue Encryptable::DecryptionError
    "Unable to decrypt"
  end

  # Create or replace credential from collected artifacts.
  # config_data is fully replaced (not merged) so re-authentication wipes any
  # stale fields from a previous login/auth method. Settings stored in metadata
  # (env-field values like google_cloud_project) are not auth data, so they
  # survive — only the two bookkeeping keys are refreshed.
  # company_id is part of the identity: the same user holds one credential per
  # company, so a re-auth must replace the right row and never overwrite another
  # company's (separately billed) token.
  #
  # `new_authorization:` marks the call as "the user just logged in again", which
  # additionally drops `default_model`. A model is only meaningful for the auth it
  # was chosen under: authenticating claude_code with a subscription OAuth login
  # after it had been a Bedrock connection left the Bedrock inference-profile ARN
  # in place, and resolve_session_model kept handing every new session a model the
  # new auth cannot invoke ("There's an issue with the selected model … Run /model").
  # Token REFRESH must not pass this — rotating a token is not a new authorization,
  # and wiping the user's pick on every refresh would be its own bug.
  # `company_id` is the company the credential was used or signed in for; an
  # agency's person stores into their agency's credential (#owner_for). A writer
  # that holds the credential itself passes its `owner:` (#owner_attributes).
  def self.from_artifacts(user_id, company_id, agent_type, artifacts_hash, new_authorization: false, owner: nil)
    owner ||= owner_for(user_id, company_id)
    credential = find_or_initialize_by(user_id: user_id, agent_type: agent_type, **owner)
    credential.config_data = artifacts_hash
    credential.status = :active
    credential.refresh_error = nil
    credential.refresh_failure_count = 0
    dropped = %w[collected_at artifact_keys]
    dropped << "default_model" if new_authorization
    preserved = (credential.metadata || {}).except(*dropped)
    credential.metadata = preserved.merge(
      "collected_at" => Time.current,
      "artifact_keys" => artifacts_hash.keys
    )
    # collected_at moves on every refresh and write-back; this is the last time a person
    # actually signed in, which is what the profile has to show after a re-login.
    credential.metadata = credential.metadata.merge("signed_in_at" => Time.current) if new_authorization
    # A new sign-in may well be another account, and a stale hold would keep it out of every team.
    credential.quota_exhausted_until = nil if new_authorization
    credential.save!
    credential.report_onboarding_connection if new_authorization
    credential
  end

  ANALYTICS_PROVIDERS = {
    "claude_code" => "anthropic", "codex" => "openai", "cursor_cli" => "cursor", "gemini_cli" => "google",
    "antigravity_cli" => "google", "grok" => "xai", "kiro_cli" => "aws"
  }.freeze

  # An agent connected while its owner is still onboarding into this company.
  def report_onboarding_connection
    membership = CompanyMembership.find_by(user_id: user_id, company_id: company_id)
    return if membership.nil? || membership.onboarding_completed?

    Analytics.capture("onboarding_agent_connected", user: user, company: membership.company,
                                                    props: { provider: ANALYTICS_PROVIDERS.fetch(agent_type, agent_type),
                                                             entry: membership.invited_at.present? ? "invite" : "signup" })
  end

  # The model this credential's sessions default to, with a vendor-retired id
  # mapped to its replacement (see BaseAdapter#migrate_model_id). Every consumer
  # — the profile select, session launch, the generated container config — reads
  # the pin through here, so a default saved before a retirement keeps working
  # instead of 404ing at session start. The stored value is left untouched: the
  # mapping is a rescue for a dead id, not a rewrite of the user's choice.
  def quota_exhausted?(at = Time.current)
    quota_exhausted_until.present? && quota_exhausted_until > at
  end

  # Whether a session could start on this login now: the test the launch preflight
  # applies (SessionService#preflight_agent_credential!), and no quota hold. The
  # current-user props ask it on every page, so a login whose expiry, kept in the
  # clear by #sync_expires_at, has not passed is answered without decrypting.
  def launchable?
    return false if !active? || quota_exhausted?
    return true if metadata&.key?("login_expires_at") && !login_expires_at&.past?

    !unrecoverably_expired?
  end

  def default_model
    stored = metadata&.dig("default_model")
    return nil if stored.blank?

    adapter.migrate_model_id(stored)
  rescue StandardError => e
    Rails.logger.warn("[AgentCredential] default_model lookup failed for #{id}: #{e.message}")
    stored
  end

  # Cache key for this credential's fetched model list (per-credential, not global).
  def models_cache_key
    "agent_models/#{agent_type}/#{id}"
  end

  # Decrypted config data. Raises Encryptable::DecryptionError when the stored
  # blob cannot be read: an unreadable credential must stop a launch with a
  # sign-in prompt, never start a session that has no credentials at all.
  def config_data
    return {} if encrypted_config_data.blank?

    JSON.parse(decrypt_secret(encrypted_config_data, column: "encrypted_config_data"))
  rescue JSON::ParserError
    raise Encryptable::DecryptionError.new("AgentCredential#encrypted_config_data (id=#{id.inspect}) is not a credential",
                                           model: "AgentCredential", record_id: id)
  end

  def config_data=(hash)
    self.encrypted_config_data = encrypt_secret(hash.to_json, column: "encrypted_config_data")
    self.metadata = (metadata || {}).merge("config_keys" => hash.keys.map(&:to_s))
  end

  # Which login blocks the credential holds (claudeAiOauth, designOauth, …) — not
  # their contents. Recorded in the clear when the data is written, because the
  # current user, credentials included, is serialized on every page, and reading
  # the keys from the blob would decrypt every credential on every request. A row
  # written before the names were recorded still decrypts, until its next write.
  def config_keys
    metadata&.dig("config_keys") || config_data.keys
  end

  # When the login the CLI runs on expires. A row written before this was recorded falls
  # back to the soonest expiry, which is what the profile used to show.
  def login_expires_at
    return expires_at unless metadata&.key?("login_expires_at")

    raw = metadata["login_expires_at"]
    raw.present? ? Time.zone.parse(raw) : nil
  end

  def signed_in_at
    raw = metadata&.dig("signed_in_at")
    raw.present? ? Time.zone.parse(raw.to_s) : nil
  end

  # Get adapter for this agent type
  def adapter
    @adapter ||= AgentCredentialsService.for(agent_type).adapter
  end

  # Generate full config for a container
  def generate_container_config(workflow_config = {})
    adapter.generate_config(config_data, workflow_config)
  end

  # Write credentials to a running container, through the session's runtime
  # (SessionContextService, ContainerRuntime.for_session).
  def write_to_container(container_id, workflow_config, runtime:)
    result = AgentCredentialsService.for(agent_type, runtime: runtime).write_to_container(container_id, config_data, workflow_config)
    touch(:last_used_at)
    result
  end

  def expiring_within?(within)
    expires_at.present? && expires_at <= within.from_now
  end

  # The live sessions currently holding a copy of this credential's tokens. `excluding` is
  # the session asking (its own container has not been handed anything yet).
  def live_holder_sessions(excluding_session_id: nil)
    scope = TerminalSession.active.where(user_id: user_id, agent_type: agent_type)
    scope = if agency_id
              scope.where(company_id: CompanyMembership.where(user_id: user_id, agency_id: agency_id).select(:company_id))
    else
              scope.where(company_id: company_id)
    end
    scope = scope.where.not(id: excluding_session_id) if excluding_session_id
    scope
  end

  # Whether a running container currently holds a copy of this credential's tokens.
  # `excluding_session_id` is the session being launched: it is the one asking, and
  # its own container has not been handed anything yet.
  def held_by_live_session?(excluding_session_id: nil)
    live_holder_sessions(excluding_session_id: excluding_session_id).exists?
  end

  # Refresh a token that would otherwise die mid-session, at the last point before a
  # container gets it. Returns the adapter's result Hash, or :not_needed / :held.
  #
  # Two guards, both about the single-use refresh token having more than one holder:
  #
  # - :held — another live container already holds these tokens. Rotating now would
  #   invalidate the copy it is running on, turning one stale session into several.
  #   That container refreshes for itself and cleanup merges the result back.
  # - the refresh lease, and the re-check once it is held — parallel launches of the
  #   same credential (or a launch racing the sweep) would otherwise each fire a
  #   refresh, and every one after the first replays a grant the server has already
  #   rotated out. A launch that finds the lease taken waits for that refresh and
  #   starts on its result.
  def refresh_if_expiring!(within: SESSION_REFRESH_THRESHOLD, excluding_session_id: nil)
    return :not_needed unless expiring_within?(within)
    return :held if rotating_refresh? && held_by_live_session?(excluding_session_id: excluding_session_id)

    outcome = with_refresh_lease do
      next :not_needed unless expiring_within?(within)

      renew!(source: :launch, margin_ms: within.in_milliseconds)
    end
    unless outcome == :busy
      # The adapter persists through AgentCredential.from_artifacts — another instance —
      # and the launch writes this one into the container. Without the reload it hands
      # over the tokens the refresh just revoked.
      reload
      return outcome
    end

    await_refresh
    return :not_needed unless expiring_within?(within)

    { status: :error, detail: "a concurrent refresh did not renew the token", permanent: false }
  end

  # The one way a stored credential is renewed — by the sweep, at launch, and when a
  # vendor API rejects the token mid-request. It exists so that every renewal records
  # its outcome the same way: success clears the error state, failure counts towards
  # condemning the credential (and mails its owner when it does), and every failure is
  # logged (#report_refresh_failure says which ones Sentry gets). Before this each caller
  # did its own subset, and the reactive path did none — 40+ Cursor refreshes a day
  # failed with a 404 and not one of them was recorded anywhere but an INFO log line.
  #
  # `source` names the caller in the report (:sweep, :launch, :unauthorized).
  # Returns the adapter's result Hash; never raises.
  def renew!(source:, margin_ms: nil, blocks: nil)
    result = begin
      # Omitted rather than passed as nil: an adapter's own default margin must survive.
      options = { margin_ms: margin_ms, blocks: blocks }.compact
      adapter.refresh!(self, **options)
    rescue StandardError => e
      { status: :error, detail: "#{e.class}: #{e.message}", permanent: false }
    end
    record_refresh_outcome(result, source: source)
    result
  end

  # Whether the login the CLI cannot run without is already past its expiry. Reads the
  # adapter's base expiry rather than the expires_at column, because that column is the
  # soonest expiry across every block and a lapsed add-on must not read as a dead login.
  def base_login_expired?
    ms = adapter.base_token_expires_at(config_data)
    ms.present? && ms.to_i.positive? && ms.to_i <= (Time.current.to_f * 1000).to_i
  rescue StandardError => e
    Rails.logger.warn("[AgentCredential] base_login_expired? failed for #{id}: #{e.message}")
    false
  end

  # An expired login that nothing on the launch path will repair, so starting a container
  # on it only buys 30 minutes of an agent staring at a login prompt before the no-output
  # watchdog reaps it (measured: 138 such sessions in the 14 days to 2026-09-17).
  #
  # Two ways to be unrepairable: the agent has no server-side refresh at all, or another
  # live container holds these tokens — refreshing then would rotate the grant out from
  # under it, so #refresh_if_expiring! stands down and the copy we would hand this new
  # container is the dead one.
  def unrecoverably_expired?(excluding_session_id: nil)
    return false unless base_login_expired?
    return true unless self.class.refreshable_agent_types.include?(agent_type)

    rotating_refresh? && held_by_live_session?(excluding_session_id: excluding_session_id)
  end

  # Whether renewing invalidates the grant it replaces. Only then does a live container's
  # copy go stale under a refresh; a static refresh token can be renewed with holders.
  def rotating_refresh?
    adapter.rotation_for(config_data) == :rotating
  end

  # Returns whether this failure is the one that condemned the credential.
  # `add_on_only`: the base login did not fail, only a grant layered onto it (Claude's
  # designOauth). Sessions run on the base login, so the failure is recorded and never counted
  # towards MAX_REFRESH_FAILURES.
  def mark_refresh_error!(message, permanent: false, add_on_only: false)
    was_active = active?
    self.refresh_failure_count = refresh_failure_count.to_i + 1 unless add_on_only
    self.refresh_error = message.to_s.truncate(500)
    self.status = :error if permanent || (!add_on_only && refresh_failure_count >= MAX_REFRESH_FAILURES)
    save!
    condemned = was_active && error?
    # Once, on the crossing. A credential that can no longer be renewed needs the person
    # who owns it to sign in again, and until now nothing told them: the row went to
    # error, the profile badge kept saying "Connected", and the first sign was a workflow
    # run that came back empty.
    notify_refresh_failure if condemned
    condemned
  end

  def clear_refresh_error!
    self.status = :active
    self.refresh_error = nil
    self.refresh_failure_count = 0
    save!
  end

  # The block a refresh token we have since replaced belonged to, or nil when the token
  # was never ours or was replaced too long ago to vouch for.
  def retired_refresh_token_block(token)
    entry = retired_refresh_tokens[self.class.refresh_token_digest(token)]
    retired_recently?(entry) ? entry["block"] : nil
  end

  # A container's copy of a block whose refresh token we have since replaced (rotated here,
  # or refused by the vendor and cleared) is stale: merging it back re-arms a dead grant.
  def without_retired_grants(captured)
    stale = adapter.refresh_tokens(captured).select { |_block, token| retired_refresh_token_block(token) }
    return captured if stale.empty?

    Rails.logger.info("[AgentCredential] credential=#{id} dropped stale write-back of #{stale.keys.join(', ')}")
    captured.except(*stale.keys)
  end

  private

  def retired_refresh_tokens
    metadata&.dig("retired_refresh_tokens") || {}
  end

  def retired_recently?(entry)
    return false unless entry.is_a?(Hash)

    retired_at = Time.zone.parse(entry["at"].to_s)
    retired_at.present? && retired_at > RETIRED_REFRESH_TOKEN_TTL.ago
  rescue ArgumentError
    false
  end

  # Remembers the refresh tokens this write replaces, by digest. A container still holding
  # one of them is a holder we have not yet handed the new grant to, not an impostor: the
  # broker answers it with the current tokens instead of letting it spend a dead one and be
  # logged out.
  #
  # A write that puts a new refresh token in place is handed to every live holder. That
  # includes a re-login after the vendor refused the old grant, when the refused block no
  # longer carries a refresh token to compare against.
  def retire_replaced_refresh_tokens
    return unless persisted?

    before = adapter.refresh_tokens(stored_config_data || {})
    after = adapter.refresh_tokens(config_data)
    replaced = before.reject { |block, token| after[block] == token }
    granted = after.reject { |block, token| before[block] == token }
    return if replaced.empty? && granted.empty?

    now = Time.current.utc.iso8601(6)
    retired = retired_refresh_tokens.select { |_digest, entry| retired_recently?(entry) }
    replaced.each { |block, token| retired[self.class.refresh_token_digest(token)] = { "block" => block, "at" => now } }
    self.metadata = (metadata || {}).merge(
      "retired_refresh_tokens" => retired.sort_by { |_digest, entry| entry["at"] }.last(MAX_RETIRED_REFRESH_TOKENS).to_h
    )
    return if granted.empty?

    self.metadata = metadata.merge("refresh_token_granted_at" => now)
    @rotation_fan_out = ActiveSupport::IsolatedExecutionState[:agent_credential_fan_out] || :all_holders
  rescue Encryptable::DecryptionError
    nil
  end

  def stored_config_data
    stored = attribute_in_database(:encrypted_config_data)
    return nil if stored.blank?

    JSON.parse(decrypt_secret(stored, column: "encrypted_config_data"))
  rescue JSON::ParserError
    nil
  end

  def rotation_to_fan_out?
    !@rotation_fan_out.nil?
  end

  def fan_out_rotation
    mode = @rotation_fan_out
    @rotation_fan_out = nil
    return if mode == :inline || !active?

    origin = mode.is_a?(Hash) ? mode[:origin_session_id] : nil
    result = TemporalService.start_workflow(
      TemporalWorkflowRegistry.workflows["agent_credential_fan_out_workflow"],
      { credential_id: id, origin_session_id: origin },
      id: "agent-credential-fan-out-#{id}-#{SecureRandom.hex(6)}"
    )
    return if result[:ok]

    # The holders still adopt the grant through the refresh broker on their next refresh.
    Rails.logger.warn("[AgentCredential] fan-out for credential #{id} not started: #{result[:error]}")
  end

  def record_refresh_outcome(result, source:)
    case result[:status]
    when :refreshed
      clear_refresh_error! if refresh_error.present? || error?
    when :not_needed
      # A credential with no expiry (an API key, a Bedrock connection) is never refreshed,
      # so nothing else would ever clear an error a failed attempt left on it — and every
      # sweep still selects it, one transient failure away from condemning it.
      clear_refresh_error! if active? && expires_at.nil? && refresh_error.present?
    when :error
      sign_in_required = self.class.sign_in_required?(result)
      condemned = mark_refresh_error!(result[:detail], permanent: self.class.permanent_failure?(result),
                                                             add_on_only: result[:add_on_only])
      Rails.logger.warn("[AgentCredential] refresh failed credential=#{id} agent_type=#{agent_type} source=#{source} " \
                        "sign_in_required=#{sign_in_required} failures=#{refresh_failure_count} status=#{status} " \
                        "detail=#{result[:detail]}")
      report_refresh_failure(result[:detail], source: source) if condemned && !sign_in_required
    end
  end

  # Sentry gets only a failure that may be ours, and only the one that condemns the
  # credential. A login the vendor ended — its grant refused, its session over — is not
  # something we can fix: its owner is mailed and has to sign in again. A single network
  # blip is usually gone by the next sweep; MAX_REFRESH_FAILURES of them in a row are not.
  def report_refresh_failure(detail, source:)
    Rails.error.report(
      RefreshFailed.new(self, source: source, detail: detail),
      handled: true,
      severity: :error,
      source: REFRESH_ERROR_SOURCE,
      context: { agent_type: agent_type, credential_id: id, refresh_source: source.to_s,
                 failure_count: refresh_failure_count }
    )
  end

  def notify_refresh_failure
    return if user&.email.blank?

    AgentCredentialMailer.refresh_failed(self).deliver_later
    inbox_company = company || CompanyMembership.active.find_by(user_id: user_id, agency_id: agency_id)&.company
    Notifications.publish("agent_credential.needs_login", subject: self, company: inbox_company) if inbox_company
  rescue StandardError => e
    # A credential that cannot be renewed is already the problem; failing to post the
    # letter about it must not also fail the sweep that discovered it.
    Rails.logger.warn("[AgentCredential] refresh-failure notice not sent for #{id}: #{e.message}")
  end

  def resolve_login_notice
    Notifications.resolve("agent_credential.needs_login", subject: self, resolution: "reconnected")
  end

  # A runtime joins the end of its member's order the first time it is connected.
  # One removed and connected again keeps the place it had. One statement, so two
  # logins finishing together cannot drop each other's runtime.
  def join_runtime_order
    memberships = if agency_id
                    AgencyMembership.where(user_id: user_id, agency_id: agency_id)
                                    .where.not("? = ANY(runtime_order)", agent_type)
                                    .update_all([ "runtime_order = array_append(runtime_order, ?)", agent_type ])
                    CompanyMembership.where(user_id: user_id, agency_id: agency_id)
    else
                    CompanyMembership.where(user_id: user_id, company_id: company_id)
    end
    memberships.where.not("? = ANY(runtime_order)", agent_type)
               .update_all([ "runtime_order = array_append(runtime_order, ?)", agent_type ])
  end

  # A credential only makes sense while its owner belongs to that company;
  # otherwise it would bill a company the user has no relationship with.
  def exactly_one_owner
    errors.add(:base, "belongs to a company or to an agency, never both") unless company_id.present? ^ agency_id.present?
  end

  def owner_is_on_the_agency_staff
    return if user_id.blank? || agency_id.blank?
    return if AgencyMembership.not_revoked.exists?(user_id: user_id, agency_id: agency_id)

    errors.add(:agency, "must be one the user works for")
  end

  def owner_is_a_member_of_the_company
    return if user_id.blank? || company_id.blank?
    return if CompanyMembership.exists?(user_id: user_id, company_id: company_id)

    errors.add(:company, "must be one the user is a member of")
  end

  def invalidate_models_cache
    Rails.cache.delete(models_cache_key)
  end

  # Derive expires_at from the adapter's soonest token expiry (epoch ms → Time).
  # nil when the agent's tokens carry no expiry (e.g. codex/cursor today), which
  # keeps the credential always-active in `.active` (its expiry is unknown, not past).
  #
  # The base login's own expiry is recorded beside it: expires_at is the soonest across
  # every block (it is when the sweep must wake up), so an add-on such as Claude's design
  # token would otherwise decide what the profile says about the login itself. Kept in
  # metadata, in the clear, for the same reason as config_keys.
  def sync_expires_at
    ms = adapter.token_expires_at(config_data)
    self.expires_at = ms ? Time.zone.at(ms / 1000.0) : nil
    base_ms = adapter.base_token_expires_at(config_data)
    self.metadata = (metadata || {}).merge("login_expires_at" => base_ms ? Time.zone.at(base_ms / 1000.0).iso8601 : nil)
  rescue StandardError => e
    Rails.logger.warn("[AgentCredential] sync_expires_at failed for #{id}: #{e.message}")
    self.expires_at = nil
  end
end
