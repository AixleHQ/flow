# frozen_string_literal: true

module AzureAccess
  # Hands a workflow step's session what its Azure role needs (docs/design/cloud-access-integration.md
  # §4.2): with a resource, an Entra access token Rails exchanged in this request; without one, the
  # signed JWT itself, for the SDKs, Terraform and `az` to exchange in the container.
  class CredentialVendor
    # A step's tools ask again and again; within this margin of expiry a fresh one is made,
    # before it the last one is handed out again.
    REFRESH_SKEW = 5.minutes

    def initialize(session:, role_name:, resource: nil)
      @session = session
      @role_name = role_name.to_s
      @resource = resource.presence && Resources.resolve(resource)
    end

    def call
      role = entitled_role!
      issuance = single_flight(role) { reusable_issuance(role) || issue!(role) }
      arm_redaction!
      issuance
    end

    def to_response_json
      issuance = call
      expires_in = (issuance.expires_at - Time.current).to_i
      if issuance.assertion?
        role = issuance.azure_role
        { "assertion" => issuance.credential, "expires_in" => expires_in, "tenant_id" => issuance.tenant_id,
          "client_id" => issuance.client_id, "subscription_id" => role&.subscription_id }.compact.to_json
      else
        { "access_token" => issuance.credential, "expires_in" => expires_in, "token_type" => "Bearer",
          "resource" => issuance.resource }.to_json
      end
    end

    private

    attr_reader :session, :role_name, :resource

    def entitled_role!
      raise NotEntitledError, "only an active workflow step may use an Azure role" unless step_session?

      role = AzureRole.for_project(session.project)
                      .where(id: SessionConfigResolver.new(session).resolve_azure_role_ids)
                      .find_by(name: role_name)
      raise NotEntitledError, "Azure role #{role_name.inspect} is not attached to this step" if role.nil?
      raise NotEntitledError, "the project's Cloud access integration is not connected" unless role.integration.active?
      if draft? && !role.allow_drafts
        raise NotEntitledError, "Azure role #{role.name} does not allow draft test runs: turn on Allow draft test " \
                                "runs on the role, or run the saved workflow"
      end

      role
    end

    def step_session?
      session.active? && session.workflow_step? && session.step_run&.step.present?
    end

    def draft?
      OidcIssuer::Subject.kind_for_step(session.step_run.step) == "draft"
    end

    def reusable_issuance(role)
      AzureCredentialIssuance.for_session(session)
                             .where(azure_role_id: role.id, resource: resource, expires_at: REFRESH_SKEW.from_now..)
                             .order(created_at: :desc).first
    end

    def issue!(role)
      step_run = session.step_run
      lifetime = resource ? OidcIssuer::Token::LIFETIME : role.token_lifetime_seconds.seconds
      minted = Assertion.mint(role: role, lifetime: lifetime, claims: claims(step_run))
      credential, expires_at = resource ? exchange!(role, minted) : [ minted.token, minted.expires_at ]

      AzureCredentialIssuance.create!(
        azure_role: role, project: session.project, terminal_session: session, step_run: step_run,
        user: session.user, role_name: role.name, tenant_id: role.tenant_id, client_id: role.client_id,
        resource: resource, subject: minted.subject, jti: minted.jti, credential: credential, expires_at: expires_at
      )
    end

    def exchange!(role, minted)
      token = EntraClient.new.token(tenant_id: role.tenant_id, client_id: role.client_id, assertion: minted.token,
                                    scope: Resources.scope(resource))
      [ token.token, token.expires_at ]
    rescue Error => e
      raise e.class.new(Explanation.call(e, role: role), entra_code: e.entra_code)
    end

    def claims(step_run)
      step = step_run.step
      { flow_kind: OidcIssuer::Subject.kind_for_step(step), flow_workflow: OidcIssuer::Subject.workflow_for_step(step),
        flow_project: session.project_id, flow_run: step_run.workflow_run_id, flow_session: session.id,
        flow_user: session.user_id }
    end

    # The list the container's log filters read must hold the credential before it is handed
    # out: a value that reaches a log ahead of its entry cannot be taken back.
    def arm_redaction!
      return if Sessions::SecretRegistry.publish!(session)

      raise ProviderError, "this session's log redaction could not be armed; the credential was not returned"
    end

    def single_flight(role, &)
      AzureCredentialIssuance.transaction do
        AzureCredentialIssuance.connection.execute(
          ActiveRecord::Base.sanitize_sql_array(
            [ "SELECT pg_advisory_xact_lock(hashtextextended(?, 0))", "azure:#{session.id}:#{role.id}" ]
          )
        )
        yield
      end
    end
  end
end
