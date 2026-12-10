# frozen_string_literal: true

module ToolOutputs
  class RepositoryRowResource < BaseResource
    typelize_from Repository

    attributes :id, :full_name

    typelize :string
    attribute(:display_name, &:display_name)

    attributes :source_branch, :is_private, :integration_id, :purpose
  end
end
