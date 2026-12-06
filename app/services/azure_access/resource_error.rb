# frozen_string_literal: true

module AzureAccess
  # Entra knows no resource by the name the step asked for.
  class ResourceError < Error; end
end
