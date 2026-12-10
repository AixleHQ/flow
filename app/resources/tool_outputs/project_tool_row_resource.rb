# frozen_string_literal: true

module ToolOutputs
  # One row of list_project_tools. A platform tool reads from its in-code definition: its
  # shadow row may not have been reconciled since the last deploy.
  class ProjectToolRowResource < BaseResource
    typelize_from Tool

    attributes :id, :name

    typelize :string
    attribute(:display_name) { |tool| tool.definition&.display_name.presence || tool.display_name }

    typelize "string | null"
    attribute(:description) { |tool| (tool.definition&.description.presence || tool.description)&.truncate(200) }

    attributes :source

    typelize "string[]"
    attribute(:tags) { |tool| (tool.definition&.tags || tool.tags).map(&:to_s) }

    typelize "string | null"
    attribute(:requires_integration) do |tool|
      (tool.definition&.requires_integration || tool.requires_integration)&.to_s
    end

    attributes :enabled

    attributes :current_version_number, if: proc { |tool| tool.db_source? }
  end
end
