# frozen_string_literal: true

module AzureAccess
  # Entra did not answer, answered something unreadable, or Flow could not arm the session's log
  # redaction before handing a credential out.
  class ProviderError < Error; end
end
