# frozen_string_literal: true

module AzureAccess
  # Every failure of an Azure role, translated from Entra's answers so callers and the UI never
  # see raw HTTP (docs/design/cloud-access-integration.md §4.3). `entra_code` is Entra's
  # AADSTS number when it gave one.
  class Error < StandardError
    attr_reader :entra_code

    def initialize(message = nil, entra_code: nil)
      super(message)
      @entra_code = entra_code
    end
  end
end
