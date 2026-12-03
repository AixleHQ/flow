# frozen_string_literal: true

module AwsOidc
  # The JWT Flow hands to STS (docs/design/aws-oidc-integration.md §5.2): the shared
  # OidcIssuer::Token with STS's audience and the session tags.
  module Token
    LIFETIME = OidcIssuer::Token::LIFETIME
    AUDIENCE = "sts.amazonaws.com"
    TAGS_CLAIM = "https://aws.amazon.com/tags"

    module_function

    def mint(issuer:, subject:, tags: {})
      claims = tags.any? ? { TAGS_CLAIM => tags_claim(tags) } : {}
      OidcIssuer::Token.mint(issuer: issuer, audience: AUDIENCE, subject: subject, claims: claims)
    end

    def tags_claim(tags)
      { principal_tags: tags.to_h { |key, value| [ key.to_s, [ value.to_s ] ] }, transitive_tag_keys: [] }
    end
  end
end
