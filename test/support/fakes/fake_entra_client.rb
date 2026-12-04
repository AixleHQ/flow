# frozen_string_literal: true

# Canonical fake for AzureAccess::EntraClient, the one seam tests stub for Microsoft Entra's token
# endpoint and ARM's subscription list (docs/testing.md §4, R2/R3). Kept interface-identical to
# the real client by test/services/azure_access/entra_client_contract_test.rb.
#
# Scripting:
#   fake = FakeEntraClient.new
#   fake.raise_on = { token: AzureAccess::TrustError.new("AADSTS70021: ...", entra_code: "70021") }
#   fake.subscriptions_list = [ AzureAccess::EntraClient::Subscription.new(id: "...", name: "Prod") ]
#   fake.calls  # => [[:token, { tenant_id:, client_id:, assertion:, scope: }], ...]
class FakeEntraClient
  AccessToken = AzureAccess::EntraClient::AccessToken
  Subscription = AzureAccess::EntraClient::Subscription

  attr_reader :calls
  attr_accessor :raise_on, :subscriptions_list

  def initialize
    @calls = []
    @raise_on = {}
    @sequence = 0
    @subscriptions_list = []
  end

  def token(tenant_id:, client_id:, assertion:, scope:)
    record(:token, tenant_id: tenant_id, client_id: client_id, assertion: assertion, scope: scope)
    @sequence += 1
    AccessToken.new(token: "eyJ0eXAi.fake-#{@sequence}-#{SecureRandom.hex(16)}", expires_at: Time.current + 3599)
  end

  def subscriptions(access_token)
    record(:subscriptions, access_token: access_token)
    @subscriptions_list
  end

  private

  def record(name, **args)
    @calls << [ name, args ]
    error = @raise_on[name]
    raise error if error
  end
end
