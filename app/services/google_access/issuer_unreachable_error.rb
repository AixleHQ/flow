# frozen_string_literal: true

module GoogleAccess
  # Google STS could not fetch Flow's signing keys: the issuer answers 404 or is unreachable.
  class IssuerUnreachableError < Error; end
end
