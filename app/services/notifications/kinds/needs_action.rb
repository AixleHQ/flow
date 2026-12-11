# frozen_string_literal: true

module Notifications
  module Kinds
    module NeedsAction
      # Interactive steps wait this long for a decision before the run fails
      # (Workflows::WorkflowExecutionWorkflow::INTERACTIVE_TIMEOUT).
      DECISION_WINDOW = 23.hours

      class StepAwaitingDecision < Kind
        kind "step.awaiting_decision", category: :needs_action, actionable: true, passes_mute: true,
                                       label: "A step is waiting for your decision",
                                       description: "An interactive step in your run needs Approve, Skip or Retry. " \
                                                    "The run fails after 23 hours without one.",
                                       tone: :action, icon: :pause

        RESOLUTIONS = { "approved" => "approved", "skipped" => "skipped", "retried" => "retried" }.freeze

        def recipient_ids(event) = [ event.subject.workflow_run.user_id ]

        def relevant?(event)
          step_run = event.subject
          step_run.state.to_s.in?(%w[pending running waiting_input]) && step_run.workflow_run.state.in?(%w[running paused])
        end

        def group_key(event) = "step:#{event.subject.id}"

        def params(event)
          step_run = event.subject
          run_params(step_run.workflow_run).merge(step_name: step_run.step&.name)
        end

        def title(notification)
          head = text("Step ", strong(param(notification, :step_name)), " in ", strong(param(notification, :workflow_name)))
          return head + text(" is waiting for your decision") unless notification.resolved?

          by = param(notification, :resolved_by)
          verb = RESOLUTIONS[param(notification, :resolution)]
          return head + text(" no longer needs you") unless verb

          head + text(" was #{verb}", *([ " by ", strong(by) ] if by))
        end

        def meta(notification)
          parts = [ project_name(notification), run_label(notification) ].compact
          unless notification.resolved?
            left = ((notification.created_at + DECISION_WINDOW - Time.current) / 1.hour).ceil
            parts << "fails if nobody decides within #{left} h" if left.positive?
          end
          parts
        end

        def action_label(notification) = notification.resolved? ? nil : "Open run"
        def target_path(notification) = run_path(notification)
      end

      class RunPausedOnLogin < Kind
        kind "run.paused_on_login", category: :needs_action, actionable: true,
                                    label: "A run is paused because the agent can't sign in",
                                    description: "Your run waits up to 12 hours for the agent's login to come back.",
                                    tone: :action, icon: :key

        def recipient_ids(event) = [ event.subject.user_id ]
        def relevant?(event) = event.subject.paused?
        def group_key(event) = "run.paused:#{event.subject.id}"
        def params(event) = run_params(event.subject).merge(agent_name: event.data[:agent_name])

        def title(notification)
          text(run_label(notification), " of ", strong(param(notification, :workflow_name)),
               notification.resolved? ? " is no longer paused" : " is paused: the agent can't sign in")
        end

        def meta(notification) = [ project_name(notification), param(notification, :agent_name) ].compact
        def action_label(notification) = notification.resolved? ? nil : "Open run"
        def target_path(notification) = run_path(notification)
      end

      class AgentLoginExpired < Kind
        kind "agent_credential.needs_login", category: :needs_action, actionable: true,
                                             label: "Your agent login can't be renewed",
                                             description: "A CLI login you connected (Claude Code, Codex, Cursor…) " \
                                                          "needs signing in again.",
                                             tone: :action, icon: :key

        def recipient_ids(event) = [ event.subject.user_id ]
        def relevant?(event) = event.subject.error?
        def group_key(event) = "agent_credential:#{event.subject.id}"
        def params(event) = { agent_name: event.subject.agent_type.to_s.titleize }

        def title(notification)
          return text("Your ", strong(param(notification, :agent_name)), " login works again") if notification.resolved?

          text("Your ", strong(param(notification, :agent_name)),
               " login can't be renewed. Sign in again to keep your runs going.")
        end

        def meta(notification) = [ "Personal", notification.company.name ]
        def action_label(notification) = notification.resolved? ? nil : "Reconnect"
        def target_path(_notification) = profile_path
      end

      class ConnectionNeedsReconnect < Kind
        kind "oauth_credential.needs_reconnect", category: :needs_action, actionable: true,
                                                 label: "A connection you made needs reconnecting",
                                                 description: "OAuth connections you own: connectors and integrations.",
                                                 tone: :action, icon: :plug

        def recipient_ids(event)
          credential = event.subject
          credential.owner_type == "User" ? [ credential.owner_id ] : []
        end

        def relevant?(event) = event.subject.error?
        def group_key(event) = "oauth_credential:#{event.subject.id}"

        def params(event)
          credential = event.subject
          { provider: credential.provider, mcp_server_id: credential.mcp_server_id,
            connection_name: credential.mcp_server&.name || credential.provider, project_name: event.project&.name }
        end

        def title(notification)
          name = strong(param(notification, :connection_name))
          return text(name, " is connected again") if notification.resolved?

          text("Your connection to ", name, " stopped working. Reconnect it.")
        end

        def meta(notification) = [ project_name(notification) || "Personal" ].compact
        def action_label(notification) = notification.resolved? ? nil : "Reconnect"

        def target_path(notification)
          server_id = param(notification, :mcp_server_id)
          server_id ? oauth_mcp_connect_path(mcp_server_id: server_id) : profile_connections_path
        end
      end

      class JoinRequested < Kind
        kind "membership.join_requested", category: :needs_action, actionable: true, admins_only: true,
                                          label: "Someone asked to join a workspace you administer",
                                          description: "They signed in with your company's email domain and wait " \
                                                       "for approval. Done once any admin approves or declines.",
                                          tone: :action, icon: :user_question

        def recipient_ids(event)
          CompanyMembership.active.administering.where(company_id: event.company.id).pluck(:user_id)
        end

        def relevant?(event)
          membership = event.subject
          membership.invited? && membership.invited_by_id.nil?
        end

        def group_key(event) = "join_request:#{event.subject.id}"

        def params(event)
          user = event.subject.user
          { user_name: user.name, user_email: user.email, company_name: event.company.name }
        end

        def title(notification)
          who = text(strong(param(notification, :user_name)), " (#{param(notification, :user_email)})")
          if notification.resolved?
            return who + text(" was #{param(notification, :resolution) || 'answered'}", *([ " by ", strong(param(notification, :resolved_by)) ] if param(notification, :resolved_by)))
          end

          who + text(" asked to join ", strong(param(notification, :company_name)))
        end

        def meta(_notification) = [ "Workspace admin", "Signed in with your company's email domain" ]
        def action_label(notification) = notification.resolved? ? nil : "Review"
        def target_path(notification) = company_members_path(company_slug: company_slug(notification))
      end
    end
  end
end
