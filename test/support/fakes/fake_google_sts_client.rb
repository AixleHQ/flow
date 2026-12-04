# frozen_string_literal: true

# Canonical fake for GoogleAccess::StsClient, the one seam tests stub for Google's token
# exchange (docs/testing.md §4, R2/R3). Kept interface-identical to the real client by
# test/services/google_access/sts_client_contract_test.rb.
#
# Scripting:
#   fake = FakeGoogleStsClient.new
#   fake.raise_on = { service_account_token: GoogleAccess::TrustError.new("denied") }
#   fake.calls  # => [[:federated_token, { provider:, subject_token: }], ...]
class FakeGoogleStsClient
  AccessToken = GoogleAccess::StsClient::AccessToken
  TokenInfo = GoogleAccess::StsClient::TokenInfo

  attr_reader :calls
  attr_accessor :raise_on

  def initialize
    @calls = []
    @raise_on = {}
    @sequence = 0
    @issued = {}
  end

  def federated_token(provider:, subject_token:)
    record(:federated_token, provider: provider, subject_token: subject_token)
    "fake-federated-#{SecureRandom.hex(8)}"
  end

  def service_account_token(service_account_email:, federated_token:, scopes:, lifetime_seconds:)
    record(:service_account_token, service_account_email: service_account_email, federated_token: federated_token,
                                   scopes: scopes, lifetime_seconds: lifetime_seconds)
    @sequence += 1
    @issued = { email: service_account_email, scopes: scopes }
    AccessToken.new(token: "ya29.fake-#{@sequence}-#{SecureRandom.hex(16)}", expires_at: Time.current + lifetime_seconds)
  end

  def tokeninfo(access_token)
    record(:tokeninfo, access_token: access_token)
    TokenInfo.new(email: @issued[:email], scopes: @issued[:scopes] || [], expires_in: 3599)
  end

  private

  def record(name, **args)
    @calls << [ name, args ]
    error = @raise_on[name]
    raise error if error
  end
end
