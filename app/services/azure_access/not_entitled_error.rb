# frozen_string_literal: true

module AzureAccess
  # The session may not use this role: not a workflow step, not attached, a draft the role keeps
  # out, or the integration is disconnected.
  class NotEntitledError < Error; end
end
