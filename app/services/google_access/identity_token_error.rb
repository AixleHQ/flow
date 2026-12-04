# frozen_string_literal: true

module GoogleAccess
  # Google STS rejected Flow's token: the provider names another issuer or audience, its
  # attribute mapping or condition refused the claims, or the token is stale.
  class IdentityTokenError < Error; end
end
