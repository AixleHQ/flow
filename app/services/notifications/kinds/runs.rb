# frozen_string_literal: true

module Notifications
  module Kinds
    module Runs
      MINE = "Runs I started"
      TRIGGERED = "Runs a trigger started as me"

      class RunEnded < Kind
        def recipient_ids(event) = [ event.subject.user_id ]
        def params(event) = run_params(event.subject)
        def target_path(notification) = run_path(notification)

        def meta(notification)
          [ project_name(notification), count_label(notification) ].compact
        end

        private

        def count_label(notification)
          notification.count > 1 ? "latest #{run_label(notification)}" : run_label(notification)
        end
      end

      class FailedMine < RunEnded
        kind "run.failed.mine", category: :runs, setting: "run.failed", label: "A run failed", variant: MINE,
                                tone: :danger, icon: :x

        def title(notification) = text(strong(param(notification, :workflow_name)), " failed")
      end

      class FailedTriggered < RunEnded
        kind "run.failed.trigger", category: :runs, setting: "run.failed", label: "A run failed", variant: TRIGGERED,
                                   tone: :danger, icon: :x

        def group_key(event) = "run.failed.trigger:workflow:#{event.subject.workflow_id}"

        def title(notification)
          times = notification.count > 1 ? " #{notification.count} times" : ""
          text(strong(param(notification, :workflow_name)), " failed#{times}")
        end

        def meta(notification) = super + [ "started by a trigger, runs as you" ]
      end

      class FinishedMine < RunEnded
        kind "run.finished.mine", category: :runs, setting: "run.finished", label: "A run finished", variant: MINE,
                                  tone: :success, icon: :check

        def title(notification) = text(strong(param(notification, :workflow_name)), " finished")
      end

      class FinishedTriggered < RunEnded
        kind "run.finished.trigger", category: :runs, setting: "run.finished", label: "A run finished",
                                     variant: TRIGGERED, default: false, tone: :success, icon: :check

        def group_key(event) = "run.finished.trigger:workflow:#{event.subject.workflow_id}"

        def title(notification)
          times = notification.count > 1 ? " #{notification.count} times" : ""
          text(strong(param(notification, :workflow_name)), " finished#{times}")
        end

        def meta(notification) = super + [ "started by a trigger, runs as you" ]
      end

      class Cancelled < Kind
        kind "run.cancelled", category: :runs, label: "Someone else cancelled your run", tone: :neutral, icon: :ban

        def recipient_ids(event) = [ event.subject.user_id ]
        def params(event) = run_params(event.subject).merge(actor_name: event.actor&.name)

        def title(notification)
          text(strong(actor_name(notification)), " cancelled your run ", strong("##{param(notification, :run_id)}"),
               " of ", strong(param(notification, :workflow_name)))
        end

        def meta(notification) = [ project_name(notification) ].compact
        def target_path(notification) = run_path(notification)
      end

      class QuotaExceeded < Kind
        kind "run.quota_exceeded", category: :runs, label: "The agent hit its usage limit",
                                   description: "The provider's quota stopped a step in your run.",
                                   tone: :danger, icon: :gauge

        def recipient_ids(event) = [ event.subject.user_id ]
        def group_key(event) = "run.quota:#{event.subject.id}"
        def params(event) = run_params(event.subject).merge(step_name: event.data[:step_name], agent_name: event.data[:agent_name])

        def title(notification)
          agent = param(notification, :agent_name).presence || "The agent"
          text(agent, " hit its usage limit in ", strong(param(notification, :workflow_name)))
        end

        def meta(notification) = [ project_name(notification), run_label(notification), param(notification, :step_name) ].compact
        def target_path(notification) = run_path(notification)
      end

      class HandedOff < Kind
        kind "run.handed_off", category: :runs, label: "A run moved between team members",
                               description: "A quota or login problem handed your run to a teammate, or theirs to you.",
                               tone: :neutral, icon: :switch

        def recipient_ids(event) = [ event.data[:previous_user_id], event.data[:new_user_id] ].compact

        def params(event)
          run_params(event.subject).merge(
            previous_user_id: event.data[:previous_user_id], new_user_id: event.data[:new_user_id],
            previous_name: User.find_by(id: event.data[:previous_user_id])&.name,
            new_name: User.find_by(id: event.data[:new_user_id])&.name,
            team_name: event.subject.team&.name, reason: event.data[:reason]
          )
        end

        def title(notification)
          run = text(run_label(notification), " of ", strong(param(notification, :workflow_name)))
          if notification.user_id == param(notification, :new_user_id)
            run + text(" moved to you from ", strong(param(notification, :previous_name) || "a teammate"))
          else
            run + text(" moved to ", strong(param(notification, :new_name) || "a teammate"),
                       *([ ": ", param(notification, :reason) ] if param(notification, :reason).present?))
          end
        end

        def meta(notification)
          team = param(notification, :team_name)
          [ project_name(notification), ("team #{team}" if team) ].compact
        end

        def target_path(notification) = run_path(notification)
      end
    end
  end
end
