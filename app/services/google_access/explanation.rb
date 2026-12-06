# frozen_string_literal: true

module GoogleAccess
  # What a failed exchange means and what to change, for the integration page's Verify and
  # for the step that asked (docs/design/google-integration.md §9). `member` is the IAM
  # member the service account must trust for this caller. Google's own words come last.
  module Explanation
    module_function

    def call(error, role:, member:)
      issuer = OidcIssuer.integration_url(role.integration)
      case error
      when IssuerUnreachableError
        "Google could not get Flow's signing key from #{issuer}. The issuer must be reachable from the internet " \
        "over HTTPS, and the integration connected. Google said: #{error.message}"
      when IdentityTokenError
        "Google rejected Flow's token. The provider #{role.workload_identity_provider} must have issuer #{issuer}, " \
        "its default allowed audience, and the attribute mapping Flow shows. Google said: #{error.message}"
      when TrustError
        "#{role.service_account_email} does not let this caller act as it. Grant " \
        "roles/iam.workloadIdentityUser on it to #{member}. A new binding takes about two minutes to " \
        "apply. Google said: #{error.message}"
      when ConfigurationError
        "Google refused the request. The IAM Service Account Credentials API and the Security Token Service API " \
        "must be enabled in project #{role.gcp_project_number}, and the scopes must be Google scopes. " \
        "Google said: #{error.message}"
      else
        "Google did not answer: #{error.message}"
      end
    end

    def failure_kind(error)
      error.class.name.demodulize.underscore.delete_suffix("_error")
    end
  end
end
