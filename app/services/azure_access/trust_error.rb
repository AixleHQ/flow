# frozen_string_literal: true

module AzureAccess
  # The identity has no federated credential matching the token Flow signed: wrong issuer,
  # subject or audience, or none at all.
  class TrustError < Error; end
end
