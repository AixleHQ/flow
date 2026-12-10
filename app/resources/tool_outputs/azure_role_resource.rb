# frozen_string_literal: true

module ToolOutputs
  class AzureRoleResource < BaseResource
    typelize_from AzureRole

    attributes :id, :name, :kind, :tenant_id, :client_id, :subscription_id

    typelize :string
    attribute(:subject, &:subject)

    attributes :allow_drafts, :token_lifetime_seconds
  end
end
