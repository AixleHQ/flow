# frozen_string_literal: true

module OidcIssuer
  # Mints the short-lived JWT a relying party exchanges for its own credentials
  # (docs/design/aws-oidc-integration.md §5.2). Rails spends it in the same request,
  # so by default it only has to outlive one exchange; an Azure role's `--env` hands it to the
  # step, which spends it for the role's lifetime (docs/design/cloud-access-integration.md §4.2).
  module Token
    LIFETIME = 5.minutes

    Minted = Data.define(:token, :jti, :subject, :expires_at)

    module_function

    def mint(issuer:, audience:, subject:, claims: {}, lifetime: LIFETIME)
      key = SigningKeys.current!
      now = Time.current
      jti = SecureRandom.uuid
      payload = claims.merge(iss: issuer, aud: audience, sub: subject, iat: now.to_i, nbf: now.to_i,
                             exp: (now + lifetime).to_i, jti: jti)

      token = JWT.encode(payload, key.private_key, "RS256", { kid: key.kid, typ: "JWT" })
      Minted.new(token: token, jti: jti, subject: subject, expires_at: now + lifetime)
    end
  end
end
