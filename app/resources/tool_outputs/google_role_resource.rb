# frozen_string_literal: true

module ToolOutputs
  class GoogleRoleResource < BaseResource
    typelize_from GoogleRole

    attributes :id, :name, :kind

    typelize "string | null"
    attribute(:account_email, &:account_email)

    attributes :scopes, :token_lifetime_seconds
  end
end
