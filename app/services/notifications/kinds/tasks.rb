# frozen_string_literal: true

module Notifications
  module Kinds
    module Tasks
      # The assignee, or every member of the assigned team.
      def self.assignee_ids(task)
        return [ task.assignee_id ] if task.assignee_id
        return [] unless task.assignee_team_id

        ProjectTeamMember.where(project_team_id: task.assignee_team_id).pluck(:user_id)
      end

      class Assigned < Kind
        kind "task.assigned", category: :tasks, label: "A task was assigned to you or your team",
                              tone: :info, icon: :user_plus

        def recipient_ids(event)
          return [ event.data[:assignee_id] ] if event.data[:assignee_id]
          return [] unless event.data[:assignee_team_id]

          ProjectTeamMember.where(project_team_id: event.data[:assignee_team_id]).pluck(:user_id)
        end

        def relevant?(event)
          task = event.subject
          task.archived_at.nil? &&
            task.assignee_id == event.data[:assignee_id] && task.assignee_team_id == event.data[:assignee_team_id]
        end

        def params(event)
          task_params(event.subject).merge(actor_name: event.actor&.name || event.data[:agent_name],
                                           team_name: event.subject.assignee_team&.name)
        end

        def title(notification)
          who = strong(actor_name(notification))
          team = param(notification, :team_name)
          return text(who, " assigned your team ", strong(team), " ", strong(task_label(notification))) if team

          text(who, " assigned you ", strong(task_label(notification)))
        end

        def meta(notification) = [ project_name(notification), "Tasks" ].compact
        def target_path(notification) = task_path(notification)
      end

      class Commented < Kind
        kind "task.commented", category: :tasks, label: "New comment on your task",
                               description: "Tasks assigned to you or your team, tasks you created and tasks you " \
                                            "commented on. From people and from agents.",
                               tone: :tip, icon: :message

        def recipient_ids(event)
          task = event.subject
          commenters = TaskComment.where(board_task_id: task.id, author_type: :human)
                                  .where.not(id: event.data[:comment_id]).distinct.pluck(:author_id)
          (Tasks.assignee_ids(task) + [ task.created_by_id ] + commenters).compact.uniq
        end

        def relevant?(event) = TaskComment.exists?(id: event.data[:comment_id])
        def group_key(event) = "task.commented:#{event.subject.id}"

        def params(event)
          task_params(event.subject).merge(comment_id: event.data[:comment_id],
                                           actor_name: event.actor&.name || event.data[:agent_name],
                                           by_agent: event.actor.nil?)
        end

        def title(notification)
          if notification.count > 1
            return text(strong("#{notification.count} new comments"), " on ", strong(task_label(notification)))
          end

          author = param(notification, :by_agent) ? "#{actor_name(notification)} (agent)" : actor_name(notification)
          text(strong(author), " commented on ", strong(task_label(notification)))
        end

        def quotes(notifications) = excerpts(notifications, TaskComment, :comment_id, :body)

        def meta(notification) = [ project_name(notification), "Tasks" ].compact

        def target_path(notification)
          comment_id = param(notification, :comment_id)
          task_path(notification, anchor: comment_id && TaskCommentLink.anchor(comment_id))
        end
      end
    end
  end
end
