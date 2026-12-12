# frozen_string_literal: true

# A company's own Google OAuth client, and what its people may grant through it
# (docs/design/google-personal-connections.md §4, §5, §7). Company settings → Google
# Workspace calls this; it takes named parameters, never the request.
module GoogleWorkspace
  PROVIDER = "google_workspace"
  ISSUER = "https://accounts.google.com"
  AUTHORIZATION_ENDPOINT = "https://accounts.google.com/o/oauth2/v2/auth"
  TOKEN_ENDPOINT = "https://oauth2.googleapis.com/token"
  REVOCATION_ENDPOINT = "https://oauth2.googleapis.com/revoke"
  SCOPE_PREFIX = "https://www.googleapis.com/auth/"
  # Read from the ID token to check whose account it is (decision 4).
  IDENTITY_SCOPES = %w[openid email].freeze
  CLIENT_ID_FORMAT = /\A[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com\z/
  AUDIT_PREFIX = "google_workspace"

  Preset = Data.define(:key, :label, :description, :scopes, :writes, :default)

  PRESETS = [
    Preset.new(key: "mail_read", label: "Mail: read", description: "Read messages, threads and settings.",
               scopes: %w[gmail.readonly], writes: false, default: true),
    Preset.new(key: "calendar_read", label: "Calendar: read",
               description: "Read events on every calendar the person sees.",
               scopes: %w[calendar.readonly], writes: false, default: true),
    Preset.new(key: "meetings_read", label: "Meetings: read",
               description: "Read conference records, transcript entries, recording details and smart notes " \
                            "of the meetings the person can reach.",
               scopes: %w[meetings.space.readonly], writes: false, default: true),
    Preset.new(key: "drive_read", label: "Drive: read",
               description: "Read files, including the transcripts and recordings Meet saves in Drive.",
               scopes: %w[drive.readonly], writes: false, default: false),
    Preset.new(key: "mail_write", label: "Mail: organise and draft",
               description: "Label, archive and create drafts. Gmail has no drafts-only permission, so this also " \
                            "lets the agent send mail as the person.",
               scopes: %w[gmail.modify], writes: true, default: false),
    Preset.new(key: "calendar_write", label: "Calendar: edit",
               description: "Create and change events, and invite people.",
               scopes: %w[calendar.events], writes: true, default: false)
  ].freeze
  DEFAULT_PRESETS = PRESETS.select(&:default).map(&:key).freeze

  class Error < StandardError; end

  module_function

  def integration_for(company)
    company && Integration.find_by(company_id: company.id, project_id: nil, provider: PROVIDER)
  end

  # The client the company's people connect through, or nil.
  def client_for(company)
    integration_for(company)&.oauth_client
  end

  # Whether the company's people may connect their own accounts now.
  def personal_connections?(company)
    integration = integration_for(company)
    integration.present? && integration.active? && integration.oauth_client.present? &&
      integration.settings.to_h["personal_connections"] == true
  end

  # The presets the company lets its people grant, in PRESETS order.
  def allowed_presets(company)
    stored = integration_for(company)&.settings.to_h["personal_presets"]
    keys = stored.is_a?(Array) ? stored : DEFAULT_PRESETS
    PRESETS.select { |preset| keys.include?(preset.key) }
  end

  # The full scopes to ask Google for: the identity scopes and those of the presets
  # picked that the company allows. Raises Error when none of the picks is allowed.
  def scopes_for(company, preset_keys)
    allowed = allowed_presets(company).index_by(&:key)
    picked = Array(preset_keys).map(&:to_s).filter_map { |key| allowed[key] }
    raise ::Oauth::Refusal, "Pick at least one of the permissions your company allows." if picked.empty?

    (IDENTITY_SCOPES + picked.flat_map(&:scopes).map { |scope| full_scope(scope) }).uniq
  end

  def full_scope(short) = "#{SCOPE_PREFIX}#{short}"

  # "gmail.readonly" for "https://www.googleapis.com/auth/gmail.readonly"; others as they are.
  def short_scope(scope) = scope.to_s.delete_prefix(SCOPE_PREFIX)

  # The short form of each Google API scope in a granted list, the identity ones left out.
  def api_scopes(granted)
    granted.to_s.split.map { |scope| short_scope(scope) }.reject { |scope| identity_scope?(scope) }
  end

  def identity_scope?(scope)
    IDENTITY_SCOPES.include?(scope) || scope.start_with?("userinfo.", "https://www.googleapis.com/auth/userinfo.")
  end

  # Presets whose every scope the granted list holds.
  def presets_granted(granted)
    held = api_scopes(granted)
    PRESETS.select { |preset| (preset.scopes - held).empty? }.map(&:key)
  end

  # Saves the client and the personal-connection settings in one go. A blank secret keeps
  # the stored one; a client id that changes replaces the client, which ends every
  # connection made through the old one (§7).
  def save!(company:, actor:, client_id:, client_secret:, personal_connections:, presets:, request: nil)
    client_id = client_id.to_s.strip
    raise Error, "Paste the client ID Google shows, ending in .apps.googleusercontent.com." unless
      client_id.match?(CLIENT_ID_FORMAT)

    integration = integration_for(company)
    old_client = integration&.oauth_client
    replacing = old_client.present? && old_client.client_id != client_id
    if client_secret.to_s.strip.empty? && (old_client.nil? || replacing)
      raise Error, "Paste the client secret too."
    end

    end_connections!(old_client) if replacing
    Integration.transaction do
      integration ||= Integration.new(company: company, provider: PROVIDER, name: "Google Workspace")
      integration.assign_attributes(
        status: :active, connected_by: integration.connected_by || actor,
        settings: integration.settings.to_h.merge(
          "personal_connections" => personal_connections == true,
          "personal_presets" => PRESETS.map(&:key) & Array(presets).map(&:to_s)
        )
      )
      integration.save!
      old_client&.destroy! if replacing
      client = (replacing ? nil : integration.oauth_client) || integration.build_oauth_client
      client.assign_attributes(
        source: OauthClient::SOURCE_MANUAL, issuer: ISSUER, client_id: client_id,
        authorization_endpoint: AUTHORIZATION_ENDPOINT, token_endpoint: TOKEN_ENDPOINT
      )
      client.client_secret = client_secret.to_s.strip if client_secret.to_s.strip.present?
      client.save!
      audit!(integration, actor, "#{AUDIT_PREFIX}_saved", request,
             "#{actor&.email} saved the Google Workspace client #{client_id}" \
             "#{replacing ? ' (replacing the previous one)' : ''}; personal connections " \
             "#{personal_connections == true ? 'on' : 'off'}")
    end
    integration.reload
  end

  # Removes the client: every connection made through it is revoked at Google and deleted.
  def remove!(company:, actor:, request: nil)
    integration = integration_for(company)
    return unless integration

    end_connections!(integration.oauth_client)
    Integration.transaction do
      audit!(integration, actor, "#{AUDIT_PREFIX}_removed", request,
             "#{actor&.email} removed the Google Workspace client")
      integration.destroy!
    end
  end

  # A company admin ends one person's connection (offboarding, §7).
  def remove_connection!(company:, credential_id:, actor:, request: nil)
    client = client_for(company)
    credential = client && client.oauth_credentials.find_by(id: credential_id, owner_type: "User")
    raise ActiveRecord::RecordNotFound, "no such connection" unless credential

    UserConnection.end_connection!(credential)
    audit!(integration_for(company), actor, "#{AUDIT_PREFIX}_connection_removed", request,
           "#{actor&.email} removed #{credential.account_login || 'a person'}'s Google connection")
  end

  # Each person's connection on the company's client, for the admin's list.
  def connections_of(company)
    client = client_for(company)
    return OauthCredential.none unless client

    client.oauth_credentials.where(owner_type: "User", provider: OauthCredential::GOOGLE_PROVIDER)
          .includes(:owner).order(:created_at)
  end

  def end_connections!(client)
    return unless client

    client.oauth_credentials.where(provider: OauthCredential::GOOGLE_PROVIDER).find_each do |credential|
      UserConnection.end_connection!(credential)
    end
  end

  def audit!(integration, actor, action, request, comment)
    Audit.create!(
      auditable: integration, associated: integration.company, user: actor, username: actor&.email,
      action: action, comment: comment, remote_address: request&.remote_ip, request_uuid: request&.uuid
    )
  end
end
