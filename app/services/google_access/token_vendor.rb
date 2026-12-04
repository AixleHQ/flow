# frozen_string_literal: true

module GoogleAccess
  # Hands a workflow step's session a one-hour Google access token for an attached role
  # (docs/design/google-integration.md §6). The container's `aixle-google-token` asks; Rails
  # signs a token, spends it on Google STS and IAM Credentials in the same request and
  # returns the access token. Flow's token never leaves this process.
  class TokenVendor
    # A step's tools ask again and again; within this margin of expiry a fresh token is
    # made, before it the last one is handed out again.
    REFRESH_SKEW = 5.minutes

    def initialize(session:, role_name:)
      @session = session
      @role_name = role_name.to_s
    end

    def call
      role = entitled_role!
      issuance = single_flight(role) { reusable_issuance(role) || exchange!(role) }
      arm_redaction!
      issuance
    end

    # The document the GCE metadata server returns, so code written for it reads this too.
    def to_token_json
      issuance = call
      { "access_token" => issuance.access_token, "expires_in" => (issuance.expires_at - Time.current).to_i,
        "token_type" => "Bearer" }.to_json
    end

    private

    attr_reader :session, :role_name

    def entitled_role!
      raise NotEntitledError, "only an active workflow step may use a Google role" unless step_session?

      role = GoogleRole.for_project(session.project)
                       .where(id: SessionConfigResolver.new(session).resolve_google_role_ids)
                       .find_by(name: role_name)
      raise NotEntitledError, "Google role #{role_name.inspect} is not attached to this step" if role.nil?
      raise NotEntitledError, "the project's Cloud access integration is not connected" unless role.integration.active?

      role
    end

    def step_session?
      session.active? && session.workflow_step? && session.step_run&.step.present?
    end

    def reusable_issuance(role)
      GoogleCredentialIssuance.for_session(session)
                              .where(google_role_id: role.id, expires_at: REFRESH_SKEW.from_now..)
                              .order(created_at: :desc).first
    end

    def exchange!(role)
      step_run = session.step_run
      step = step_run.step
      subject = OidcIssuer::Subject.for_step(step)
      minted = Token.mint(role: role, subject: subject, claims: claims(step_run, step))
      token = explained(role, step) { ServiceAccountExchange.new(role: role).call(minted.token) }

      GoogleCredentialIssuance.create!(
        google_role: role, project: session.project, terminal_session: session, step_run: step_run,
        user: session.user, role_name: role.name, kind: role.kind, account_email: role.account_email,
        scopes: role.scopes, subject: subject, jti: minted.jti, access_token: token.token, expires_at: token.expires_at
      )
    end

    def claims(step_run, step)
      { flow_kind: OidcIssuer::Subject.kind_for_step(step), flow_workflow: OidcIssuer::Subject.workflow_for_step(step),
        flow_project: session.project_id, flow_run: step_run.workflow_run_id, flow_session: session.id,
        flow_user: session.user_id }
    end

    # The step's agent reads this message from the helper's stderr and passes it on, so it
    # names the binding this workflow needs rather than only Google's words.
    def explained(role, step)
      yield
    rescue Error => e
      raise e.class.new(Explanation.call(e, role: role, member: members(role, step)), google_code: e.google_code)
    end

    # The page's default binding names the kind of caller, its "only specific workflows"
    # option the workflow (docs/design/google-integration.md §5.3); either lets this step in.
    def members(role, step)
      kind = OidcIssuer::Subject.kind_for_step(step)
      everyone = kind == "draft" ? "every draft test run" : "every workflow"
      "#{role.principal_set('kind', kind)} (#{everyone} of the project) or " \
        "#{role.principal_set('workflow', OidcIssuer::Subject.workflow_for_step(step))} (this one only)"
    end

    # The list the container's log filters read must hold the token before it is handed
    # out: a value that reaches a log ahead of its entry cannot be taken back.
    def arm_redaction!
      return if Sessions::SecretRegistry.publish!(session)

      raise ProviderError, "this session's log redaction could not be armed; the token was not returned"
    end

    def single_flight(role, &)
      GoogleCredentialIssuance.transaction do
        GoogleCredentialIssuance.connection.execute(
          ActiveRecord::Base.sanitize_sql_array(
            [ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", "google:#{session.id}:#{role.id}" ]
          )
        )
        yield
      end
    end
  end
end
