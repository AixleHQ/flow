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

      # A comment's text as the Inbox quotes it: plain words, each @mention as its name.
      def self.comment_quotes(notifications)
        bodies = TaskComment.where(id: notifications.filter_map { |n| n.params["comment_id"] }).pluck(:id, :body).to_h
        notifications.to_h do |n|
          text = MarkdownPlainText.strip(TaskComments::Mentions.plain(bodies[n.params["comment_id"]]))
          [ n.id, text.squish.truncate(200).presence ]
        end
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

        # Whoever the comment mentions hears about it as a question (task.mentioned) instead.
        def recipient_ids(event)
          task = event.subject
          commenters = TaskComment.where(board_task_id: task.id, author_type: :human)
                                  .where.not(id: event.data[:comment_id]).distinct.pluck(:author_id)
          mentioned = TaskCommentMention.where(task_comment_id: event.data[:comment_id]).flat_map(&:recipient_ids)
          (Tasks.assignee_ids(task) + [ task.created_by_id ] + commenters).compact.uniq - mentioned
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

        def quotes(notifications) = Tasks.comment_quotes(notifications)

        def meta(notification) = [ project_name(notification), "Tasks" ].compact

        def target_path(notification)
          comment_id = param(notification, :comment_id)
          task_path(notification, anchor: comment_id && TaskCommentLink.anchor(comment_id))
        end
      end

      # A comment @mentions you, or a team you are on (docs/design/task-comment-mentions.md).
      class Mentioned < Kind
        kind "task.mentioned", category: :needs_action, actionable: true, passes_mute: true,
                               label: "A comment asks you or your team",
                               description: "A task comment @mentions you or a team you are on. It waits here " \
                                            "until you reply to the comment or mark it answered.",
                               tone: :action, icon: :at

        def recipient_ids(event) = event.subject.recipient_ids
        def relevant?(event) = !event.subject.answered?

        def params(event)
          mention = event.subject
          task_params(mention.task_comment.board_task).merge(
            comment_id: mention.task_comment_id, team_name: mention.project_team&.name,
            actor_name: event.actor&.name || event.data[:agent_name], by_agent: event.actor.nil?
          )
        end

        def title(notification)
          author = param(notification, :by_agent) ? "#{actor_name(notification)} (agent)" : actor_name(notification)
          team = param(notification, :team_name)
          whom = team ? text(" asked your team ", strong(team), " on ") : text(" asked you on ")
          head = text(strong(author)) + whom + text(strong(task_label(notification)))
          return head unless notification.resolved?

          by = param(notification, :resolved_by)
          head + text(" — answered", *([ " by ", strong(by) ] if by))
        end

        def quotes(notifications) = Tasks.comment_quotes(notifications)
        def meta(notification) = [ project_name(notification), "Tasks" ].compact
        def action_label(notification) = notification.resolved? ? nil : "Answer"

        def target_path(notification)
          task_path(notification, anchor: TaskCommentLink.anchor(param(notification, :comment_id)))
        end
      end
    end
  end
end
