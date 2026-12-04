# frozen_string_literal: true

# Canonical fake for AzureAccess::EntraClient, the one seam tests stub for Microsoft Entra's token
# endpoint and ARM (docs/testing.md §4, R2/R3). Kept interface-identical to the real client by
# test/services/azure_access/entra_client_contract_test.rb.
#
# Tokens are unsigned JWTs carrying `oid`, and for Graph the `roles`, as Entra's do.
#
# Scripting:
#   fake = FakeEntraClient.new
#   fake.raise_on = { token: AzureAccess::TrustError.new("AADSTS70021: ...", entra_code: "70021") }
#   fake.subscriptions_list = [ AzureAccess::EntraClient::Subscription.new(id: "...", name: "Prod") ]
#   fake.assignments = { "<subscription id>" => [ AzureAccess::EntraClient::RoleAssignment.new(...) ] }  # nil: denied
#   fake.graph_roles = [ "Organization.Read.All" ]
#   fake.calls  # => [[:token, { tenant_id:, client_id:, assertion:, scope: }], ...]
class FakeEntraClient
  AccessToken = AzureAccess::EntraClient::AccessToken
  Subscription = AzureAccess::EntraClient::Subscription
  RoleAssignment = AzureAccess::EntraClient::RoleAssignment
  PRINCIPAL_ID = "5c1d2e3f-4a5b-4c6d-8e7f-9a0b1c2d3e4f"

  attr_reader :calls
  attr_accessor :raise_on, :subscriptions_list, :assignments, :graph_roles

  def initialize
    @calls = []
    @raise_on = {}
    @sequence = 0
    @subscriptions_list = []
    @assignments = {}
    @graph_roles = []
  end

  def token(tenant_id:, client_id:, assertion:, scope:)
    record(:token, tenant_id: tenant_id, client_id: client_id, assertion: assertion, scope: scope)
    @sequence += 1
    claims = { oid: PRINCIPAL_ID, seq: @sequence, nonce: SecureRandom.hex(8) }
    claims[:roles] = @graph_roles if scope.start_with?("https://graph.microsoft.com") && @graph_roles.any?
    AccessToken.new(token: JWT.encode(claims, nil, "none"), expires_at: Time.current + 3599)
  end

  def subscriptions(access_token)
    record(:subscriptions, access_token: access_token)
    @subscriptions_list
  end

  def role_assignments(access_token, subscription_id:, principal_id:)
    record(:role_assignments, access_token: access_token, subscription_id: subscription_id, principal_id: principal_id)
    @assignments.fetch(subscription_id, [])
  end

  private

  def record(name, **args)
    @calls << [ name, args ]
    error = @raise_on[name]
    raise error if error
  end
end
