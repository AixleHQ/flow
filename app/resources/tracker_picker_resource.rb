# frozen_string_literal: true

# What a picker needs to attach a tracker to a workflow, a step or a new session: its handle, the
# provider and external project it points at, and whether it is the project's primary or
# read-only (docs/design/session-trackers.md §5.1). Nothing secret: no URL, no credential.
class TrackerPickerResource < ApplicationResource
  typelize :number
  attribute :id do |tracker|
    tracker.id
  end

  typelize :string
  attribute :handle do |tracker|
    tracker.handle
  end

  typelize :string
  attribute :name do |tracker|
    tracker.name
  end

  typelize :string
  attribute :provider do |tracker|
    tracker.provider.to_s
  end

  typelize :string
  attribute :external_project do |tracker|
    tracker.external_scope_id
  end

  typelize :boolean
  attribute :primary do |tracker|
    tracker.primary
  end

  typelize :string
  attribute :access do |tracker|
    tracker.access.to_s
  end

  typelize :string
  attribute :status do |tracker|
    tracker.status.to_s
  end

  # The tracker's connection also hosts an attached repository of this project (GitHub, GitLab,
  # Azure Boards): the two are separate attachments, and the builder says so (design §6.4).
  typelize :boolean
  attribute :hosts_repository do |tracker|
    Repository.for_project(tracker.project).where(integration_id: tracker.integration_id).exists?
  end
end
