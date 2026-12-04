# frozen_string_literal: true

module AzureAccess
  # The integration page's Verify for an Azure role: sign the role's own subject, the one every
  # step uses (docs/design/cloud-access-integration.md §4.1), exchange it for an ARM token and show
  # what the identity may do: the subscriptions it sees, its role assignments there with each
  # role's actions, and its Microsoft Graph application permissions. Nothing is kept.
  #
  # `role_assignments` and `graph_permissions` are nil when Flow could not read them, and empty
  # when the identity has none.
  class Verifier
    Result = Data.define(:ok, :subscriptions, :role_assignments, :graph_permissions, :failure, :message, :subject)

    # Verify answers while the person waits; an identity in more subscriptions is summed up by these.
    MAX_SUBSCRIPTIONS = 5

    def initialize(role:)
      @role = role
      @client = EntraClient.new
    end

    def call
      arm = exchange("arm")
      subscriptions = @client.subscriptions(arm.token)
      Result.new(ok: true, subscriptions: subscriptions.map { |sub| { id: sub.id, name: sub.name } },
                 role_assignments: role_assignments(arm.token, subscriptions), graph_permissions: graph_permissions,
                 failure: nil, message: nil, subject: @role.subject)
    rescue Error => e
      Result.new(ok: false, subscriptions: [], role_assignments: nil, graph_permissions: nil,
                 failure: Explanation.failure_kind(e), message: Explanation.call(e, role: @role), subject: @role.subject)
    end

    private

    def exchange(resource)
      @client.token(tenant_id: @role.tenant_id, client_id: @role.client_id,
                    assertion: Assertion.mint(role: @role, claims: claims).token,
                    scope: Resources.scope(Resources.resolve(resource)))
    end

    def role_assignments(arm_token, subscriptions)
      principal_id = claim(arm_token, "oid")
      return nil if principal_id.blank?

      lists = subscriptions.first(MAX_SUBSCRIPTIONS).map do |sub|
        @client.role_assignments(arm_token, subscription_id: sub.id, principal_id: principal_id)
      end
      return nil if lists.any?(&:nil?)

      lists.flatten.uniq { |a| [ a.role, a.scope ] }.map(&:to_h)
    end

    # Application permissions are the `roles` of a Graph token; a token is issued without any.
    def graph_permissions
      Array(claim(exchange("graph").token, "roles")).sort
    rescue Error
      nil
    end

    # Read for display only: the token came straight from Entra over TLS and is not trusted for
    # anything else, so its signature is not checked.
    def claim(token, name)
      JWT.decode(token, nil, false).first[name]
    rescue JWT::DecodeError
      nil
    end

    def claims
      { flow_kind: "verify", flow_workflow: "verify", flow_project: @role.integration.project_id }
    end
  end
end
