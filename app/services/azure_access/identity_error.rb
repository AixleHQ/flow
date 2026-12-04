# frozen_string_literal: true

module AzureAccess
  # The tenant or the application is not there, or the application is disabled.
  class IdentityError < Error; end
end
