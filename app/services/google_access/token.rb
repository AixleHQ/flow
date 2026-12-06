# frozen_string_literal: true

module GoogleAccess
  # The JWT Flow hands to Google STS (docs/design/google-integration.md §5.2): the shared
  # OidcIssuer::Token with the provider's audience and the `flow_*` claims an attribute
  # mapping reads. Every claim is present on every token and is a string: a mapping fails on
  # a missing claim and refuses a number ("must be of type STRING").
  module Token
    CLAIMS = %w[flow_kind flow_workflow flow_project flow_run flow_session flow_user].freeze
    # What the customer's provider maps (§5.3); bindings name `attribute.kind` and
    # `attribute.workflow`.
    ATTRIBUTE_MAPPING = "google.subject=assertion.sub,attribute.kind=assertion.flow_kind," \
                        "attribute.workflow=assertion.flow_workflow"

    module_function

    def mint(role:, subject:, claims:)
      OidcIssuer::Token.mint(issuer: OidcIssuer.integration_url(role.integration), audience: role.audience,
                             subject: subject, claims: CLAIMS.to_h { |name| [ name, claims[name.to_sym].to_s ] })
    end
  end
end
