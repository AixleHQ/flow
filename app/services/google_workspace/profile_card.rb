# frozen_string_literal: true

module GoogleWorkspace
  # What the profile's Google card shows besides the connection itself: the permissions
  # the company lets the person grant, those they granted, and every time an agent took
  # their token (docs/design/google-personal-connections.md §7).
  class ProfileCard
    RECENT_USE = 20

    def initialize(user:, company:)
      @user = user
      @company = company
    end

    def to_h
      credential = UserConnection.latest_connection_of(@user, @company)
      granted = credential&.scopes
      {
        presets: GoogleWorkspace.allowed_presets(@company).map { |preset| preset_props(preset) },
        granted_presets: granted ? GoogleWorkspace.presets_granted(granted) : [],
        granted_scopes: granted ? GoogleWorkspace.api_scopes(granted) : [],
        recent_use: recent_use
      }
    end

    private

    def preset_props(preset)
      { key: preset.key, label: preset.label, description: preset.description, writes: preset.writes }
    end

    def recent_use
      return [] unless @company

      UserTokenIssuance.where(acting_for_user_id: @user.id, company_id: @company.id,
                              provider: OauthCredential::GOOGLE_PROVIDER)
                       .includes(:project, terminal_session: { step_run: [ :step, { workflow_run: :workflow } ] })
                       .order(created_at: :desc).limit(RECENT_USE).map { |issuance| use_props(issuance) }
    end

    def use_props(issuance)
      step_run = issuance.terminal_session&.step_run
      { at: issuance.created_at.utc.iso8601, project_name: issuance.project.name,
        workflow_name: step_run&.workflow_run&.workflow&.name, step_name: step_run&.step&.name,
        run_id: step_run&.workflow_run_id, session_id: issuance.terminal_session_id }
    end
  end
end
