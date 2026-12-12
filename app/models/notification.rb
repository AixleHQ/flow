# frozen_string_literal: true

# One item in a person's Inbox (docs/design/notifications.md). Rows are written by
# Notifications::FanOut only; what a row says comes from its kind in Notifications::Registry.
class Notification < ApplicationRecord
  belongs_to :user
  belongs_to :company, optional: true
  belongs_to :project, optional: true
  belongs_to :subject, polymorphic: true, optional: true
  belongs_to :actor, class_name: "User", optional: true

  validates :kind, presence: true, inclusion: { in: ->(_) { Notifications::Registry.keys } }
  validates :last_occurred_at, presence: true
  validates :company, presence: true, unless: :product_update?

  scope :active, -> { where(archived_at: nil) }
  scope :unread, -> { where(read_at: nil) }
  scope :open_actions, -> { where(kind: Notifications::Registry.actionable_keys, resolved_at: nil) }
  scope :recent_first, -> { order(last_occurred_at: :desc, id: :desc) }

  def kind_definition
    Notifications::Registry.fetch(kind)
  end

  attr_writer :quote

  def quote
    return @quote if defined?(@quote)

    @quote = kind_definition.quote(self)
  end

  def product_update? = Notifications::Registry.by_key[kind]&.category == :product

  def unread? = read_at.nil?
  def resolved? = resolved_at.present?
  def needs_action? = kind_definition.actionable? && !resolved?
end
