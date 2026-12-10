# frozen_string_literal: true

module ToolOutputs
  class AwsOidcRoleResource < BaseResource
    typelize_from AwsOidcRole

    attributes :id, :name, :role_arn

    typelize "string | null"
    attribute(:account_id, &:account_id)

    attributes :region, :session_duration_seconds
  end
end
