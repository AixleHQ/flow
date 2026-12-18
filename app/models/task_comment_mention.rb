# frozen_string_literal: true

# A person or a project team that a task comment @mentions: a question waiting on them
# (docs/design/task-comment-mentions.md). It stays open until the person, or anyone on the
# team, replies in its comment's thread after it, or someone marks it answered. Rows are
# written by TaskComments::Mentions only, from the comment's body.
class TaskCommentMention < ApplicationRecord
  belongs_to :task_comment
  belongs_to :user, optional: true
  belongs_to :project_team, optional: true
  belongs_to :resolved_by, class_name: "User", optional: true

  validate :one_target

  scope :unanswered, -> { where(resolved_at: nil) }
  scope :answered, -> { where.not(resolved_at: nil) }
  scope :of_task, ->(task) { joins(:task_comment).where(task_comments: { board_task_id: task.id }) }
  scope :of_project, ->(project) { joins(task_comment: :board_task).where(board_tasks: { project_id: project.id }) }
  scope :waiting_on, lambda { |user_id|
    where(user_id: user_id).or(where(project_team_id: ProjectTeamMember.where(user_id: user_id).select(:project_team_id)))
  }

  after_destroy { Notifications.forget(self) }

  def team? = project_team_id.present?
  def answered? = resolved_at.present?

  # [kind, id], as TaskComments::Mentions reads it from a body.
  def target = team? ? [ "team", project_team_id ] : [ "user", user_id ]

  def label = [ project_team, user ].compact.first&.name

  def recipient_ids
    return [ user_id ] unless team?

    ProjectTeamMember.where(project_team_id: project_team_id).pluck(:user_id)
  end

  # The person or team asked, and whoever asked (for an agent's comment, its run's person).
  def answerable_by?(person)
    return false unless person
    return true if task_comment.author_id == person.id

    recipient_ids.include?(person.id)
  end

  # `resolution` is "replied" when a comment answered it, "answered" when someone marked it.
  # An agent marks it for its run's person (`by`) and is named as the one who answered.
  def answer!(by:, resolution:, agent_name: nil)
    return false if answered?

    update!(resolved_at: Time.current, resolved_by: by, resolved_by_agent: agent_name)
    Notifications.resolve("task.mentioned", subject: self, by: answered_by_name, resolution: resolution)
    true
  end

  def answered_by_name
    person = resolved_by&.name
    resolved_by_agent ? "#{resolved_by_agent} (agent)" : person
  end

  private

  def one_target
    errors.add(:base, "must name one person or one team") unless [ user_id, project_team_id ].compact.size == 1
  end
end
