# frozen_string_literal: true

module AzureAccess
  # The integration page's Verify for an Azure role: sign the role's own subject, the one every
  # step uses (docs/design/cloud-access-integration.md §4.1), exchange it for an ARM token and list
  # the subscriptions the identity can see. Nothing is kept.
  class Verifier
    Result = Data.define(:ok, :subscriptions, :failure, :message, :subject)

    def initialize(role:)
      @role = role
    end

    def call
      client = EntraClient.new
      token = client.token(tenant_id: @role.tenant_id, client_id: @role.client_id,
                           assertion: Assertion.mint(role: @role, claims: claims).token,
                           scope: Resources.scope(Resources.resolve("arm")))
      subscriptions = client.subscriptions(token.token).map { |sub| { id: sub.id, name: sub.name } }
      Result.new(ok: true, subscriptions: subscriptions, failure: nil, message: nil, subject: @role.subject)
    rescue Error => e
      Result.new(ok: false, subscriptions: [], failure: Explanation.failure_kind(e),
                 message: Explanation.call(e, role: @role), subject: @role.subject)
    end

    private

    def claims
      { flow_kind: "verify", flow_workflow: "verify", flow_project: @role.integration.project_id }
    end
  end
end
