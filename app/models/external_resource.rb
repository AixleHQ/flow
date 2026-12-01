# frozen_string_literal: true

# A board task's link to an object in an external system — for trackers, the
# issue a task is about. Identity is the external system's own
# (provider, instance, external_id), never the connection that saw it, so a link
# survives a reconnect or a second connection to the same tracker.
class ExternalResource < ApplicationRecord
  TRACKER_ISSUE = "tracker_issue"
  PULL_REQUEST = "pull_request"
  EMAIL_THREAD = "email_thread"

  belongs_to :board_task

  validates :kind, :provider, :instance, :external_id, presence: true
  validates :external_id, uniqueness: { scope: %i[board_task_id kind provider instance] }

  scope :tracker_issues, -> { where(kind: TRACKER_ISSUE) }
  # The pull requests a task lists: only links that know their repository and number.
  # Links a trigger wrote before those were stored have nothing to show.
  scope :listed_pull_requests, -> {
    where(kind: PULL_REQUEST).where("COALESCE(data->>'repository', '') <> '' AND COALESCE(data->>'number', '') <> ''")
  }
  scope :identifying, ->(provider:, instance:, external_id:, kind: TRACKER_ISSUE) {
    where(kind: kind, provider: provider.to_s, instance: instance.to_s, external_id: external_id.to_s)
  }

  def key = data["key"]
  def url = data["url"]
end
