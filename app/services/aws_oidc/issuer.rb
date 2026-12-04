# frozen_string_literal: true

module AwsOidc
  # One issuer per AWS OIDC integration (docs/design/aws-oidc-integration.md §5.1), so an
  # IAM OIDC provider trusts one project's integration and never every tenant of the
  # instance, even under a trust policy that checks only the audience.
  module Issuer
    module_function

    def url(integration)
      OidcIssuer.integration_url(integration)
    end
  end
end
