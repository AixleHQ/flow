# frozen_string_literal: true

module Notifications
  module Kinds
    module Personal
      # Written by Notifications::AppSignIns, not through FanOut: a sign-in belongs to no company.
      class AppSignedIn < Kind
        kind "app.signed_in", category: :personal, label: "One of Aixle's own apps signed in to your account",
                              description: "Aixle Work or the Aixle CLI, with when and from which browser",
                              tone: :info, icon: :shield

        def companyless? = true
        # An app posing as Aixle Work would hide its own sign-in.
        def app_may_change? = false

        def title(notification)
          text(strong(param(notification, :app)), " signed in to your account")
        end

        def meta(notification) = [ param(notification, :device), param(notification, :ip) ].compact
        def action_label(_notification) = "Not you? Sign it out"
        def target_path(_notification) = security_profile_path
      end

      class TeamMembershipChanged < Kind
        kind "team.membership_changed", category: :personal, label: "You were added to a team or taken out of one",
                                        tone: :neutral, icon: :users

        def recipient_ids(event) = [ event.data[:user_id] ]

        def params(event)
          team = event.subject
          { team_name: team.name, project_name: team.project&.name, change: event.data[:change],
            reason: event.data[:reason], actor_name: event.actor&.name }
        end

        def title(notification)
          team = strong(param(notification, :team_name))
          return text("You were taken out of team ", team) if param(notification, :change) == "removed"
          return text(strong(actor_name(notification)), " added you to team ", team) if param(notification, :actor_name)

          text("You were added to team ", team)
        end

        def meta(notification) = [ project_name(notification), param(notification, :reason) ].compact

        def target_path(notification)
          return nil unless notification.project_id

          company_project_teams_path(notification.project_id, company_slug: company_slug(notification))
        end
      end

      class SessionSuspended < Kind
        kind "session.suspended", category: :personal,
                                  label: "Your session was suspended or can soon no longer be restored",
                                  tone: :neutral, icon: :clock

        def recipient_ids(event) = [ event.subject.user_id ]
        def relevant?(event) = event.subject.suspended?
        def group_key(event) = "session.suspended:#{event.subject.id}"

        def params(event)
          session = event.subject
          { session_id: session.id, stage: event.data[:stage], project_name: session.project&.name,
            restore_until: session.restore_expires_at&.to_date&.to_fs(:long), suspended_by: event.actor&.name }
        end

        def title(notification)
          session = strong("##{param(notification, :session_id)}")
          until_date = param(notification, :restore_until)
          if param(notification, :stage) == "restore_expiring"
            return text("Session ", session, " can be restored until #{until_date}")
          end

          restore = " — restore it by #{until_date}" if until_date
          if (name = param(notification, :suspended_by))
            return text(strong(name), " suspended your session ", session, *restore)
          end

          text("Your session ", session, " was suspended", *restore)
        end

        def meta(notification) = [ project_name(notification) || notification.company.name ]

        def target_path(notification)
          id = param(notification, :session_id)
          slug = company_slug(notification)
          return company_project_session_path(notification.project_id, id, company_slug: slug) if notification.project_id

          company_session_path(id, company_slug: slug)
        end
      end

      class RoleChanged < Kind
        kind "membership.role_changed", category: :personal, label: "Your role in a workspace changed",
                                        tone: :neutral, icon: :shield

        def recipient_ids(event) = [ event.subject.user_id ]
        def relevant?(event) = event.subject.active?

        def params(event)
          { company_name: event.company.name, role: event.subject.role.to_s, previous_role: event.data[:previous_role] }
        end

        def title(notification)
          text("Your role in ", strong(param(notification, :company_name)), " is now ",
               strong(param(notification, :role).to_s.humanize))
        end

        def meta(notification)
          previous = param(notification, :previous_role)
          [ ("was #{previous.humanize}" if previous) ].compact
        end

        def target_path(_notification) = profile_path
      end

      class InvitationAccepted < Kind
        kind "membership.invitation_accepted", category: :personal, label: "Someone accepted your invitation",
                                               tone: :success, icon: :user_check

        def recipient_ids(event) = [ event.subject.invited_by_id ]

        def params(event)
          { user_name: event.subject.user.name, company_name: event.company.name }
        end

        def title(notification)
          text(strong(param(notification, :user_name)), " accepted your invitation to ",
               strong(param(notification, :company_name)))
        end

        def target_path(notification) = company_members_path(company_slug: company_slug(notification))
      end
    end
  end
end
