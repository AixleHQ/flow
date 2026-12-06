# frozen_string_literal: true

module GoogleAccess
  # The two calls that turn Flow's signed token into a service account's access token
  # (docs/design/google-integration.md §4): Google STS checks the token against the
  # role's Workload Identity provider, IAM Credentials checks the binding on the service
  # account. Shared by the step's vending and the page's Verify.
  class ServiceAccountExchange
    def initialize(role:, extra_scopes: [])
      @role = role
      @extra_scopes = extra_scopes
    end

    def call(subject_token)
      federated = client.federated_token(provider: @role.workload_identity_provider, subject_token: subject_token)
      client.service_account_token(service_account_email: @role.service_account_email, federated_token: federated,
                                   scopes: (@role.scopes + @extra_scopes).uniq,
                                   lifetime_seconds: @role.token_lifetime_seconds)
    end

    def client
      @client ||= StsClient.new
    end
  end
end
