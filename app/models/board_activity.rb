# frozen_string_literal: true

class BoardActivity < ApplicationRecord
  extend Enumerize

  belongs_to :project
  belongs_to :board_task, optional: true
  belongs_to :actor, class_name: "User", optional: true

  enumerize :event_type, in: %i[
    task_created task_updated task_deleted task_moved
    task_archived task_unarchived
    comment_added comment_updated comment_deleted asset_attached
    workflow_started workflow_completed workflow_failed workflow_cancelled
    human_help_requested
    gate_reconciled gate_stale
    review_requested review_submitted review_completed page_chat_enabled step_completed_by_person
    board_created board_updated board_deleted
  ]
  enumerize :actor_type, in: %i[human agent system]

  validates :event_type, :actor_type, presence: true

  scope :for_project, ->(project) { where(project: project) }
  # What a board's Activity panel shows: activity of the tasks whose column the
  # board holds now, and activity with no task, which every board shows.
  scope :for_board, ->(board) {
    where(project_id: board.project_id).where(board_task_id: nil).or(
      where(project_id: board.project_id, board_task_id: BoardTask.where(board_column_id: board.board_columns.select(:id)).select(:id))
    )
  }
  scope :for_task, ->(task) { where(board_task: task) }
  scope :by_event_type, ->(type) { where(event_type: type) }
  scope :by_actor_type, ->(type) { where(actor_type: type) }
  scope :since, ->(timestamp) { where("created_at >= ?", timestamp) }

  SYSTEM_DISPLAY_NAME = "System"

  # The actor's name as the feed and the supervision tool show it: the user's
  # name, else "System" for a system event nobody started, else "Deleted user".
  def actor_display_name
    return actor.name if actor
    actor_type.system? ? SYSTEM_DISPLAY_NAME : User::DELETED_DISPLAY_NAME
  end

  def self.timestamp_attributes_for_update
    []
  end
end
