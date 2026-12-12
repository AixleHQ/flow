# frozen_string_literal: true

# One Inbox item as the Inbox page and the personal MCP tool show it. What it says comes from
# its kind (Notifications::Registry), so a kind can change its words without a migration.
class NotificationResource < ApplicationResource
  typelize_from Notification

  attributes :id, :kind, :count, :last_occurred_at, :project_id, :company_id

  typelize :string
  attribute :category do |notification|
    notification.kind_definition.category.to_s
  end

  typelize :string
  attribute :kind_label do |notification|
    notification.kind_definition.label
  end

  typelize :string
  attribute :tone do |notification|
    notification.resolved? ? "neutral" : notification.kind_definition.tone.to_s
  end

  typelize :string
  attribute :icon do |notification|
    notification.kind_definition.icon.to_s
  end

  typelize "{ text: string; strong: boolean }[]"
  attribute :title do |notification|
    notification.kind_definition.title(notification)
  end

  typelize "string[]"
  attribute :meta do |notification|
    notification.kind_definition.meta(notification)
  end

  typelize :string?
  attribute :quote, &:quote

  typelize :string?
  attribute :action_label do |notification|
    notification.kind_definition.action_label(notification)
  end

  typelize :string?
  attribute :target_path do |notification|
    notification.kind_definition.target_path(notification)
  end

  typelize :boolean
  attribute :unread, &:unread?

  typelize :boolean
  attribute :resolved, &:resolved?

  typelize :boolean
  attribute :needs_action, &:needs_action?

  typelize :string?
  attribute :project_name do |notification|
    notification.params["project_name"] || (notification.project&.name if notification.project_id)
  end

  typelize :string?
  attribute :company_name do |notification|
    notification.company&.name
  end

  typelize "{ area: string; text: string }[]"
  attribute :highlights do |notification|
    notification.kind_definition.highlights(notification)
  end
end
