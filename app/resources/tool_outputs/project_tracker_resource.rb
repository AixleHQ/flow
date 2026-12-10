# frozen_string_literal: true

module ToolOutputs
  # One row of list_trackers. No credentials and no URLs.
  class ProjectTrackerResource < BaseResource
    typelize_from ProjectTracker

    attributes :id, :handle, :name

    attribute(:provider) { |tracker| tracker.provider.to_s }

    typelize :string
    attribute(:external_project, &:external_scope_id)

    attributes :primary

    attribute(:access) { |tracker| tracker.access.to_s }

    attribute(:status) { |tracker| tracker.status.to_s }
  end
end
