# frozen_string_literal: true

module Notifications
  module Kinds
    # What a client's own admins hear about the agency that works in their workspace
    # (docs/design/agency-partners.md §8.4). Never the agency's people: these are the
    # client's to know.
    module Agency
      module ClientAdmins
        def recipient_ids(event)
          CompanyMembership.active.direct.where(company_id: event.company.id, role: "admin").pluck(:user_id)
        end

        def target_path(notification) = company_settings_partner_path(company_slug: company_slug(notification))
      end

      class RequestReceived < Kind
        include ClientAdmins

        kind "agency.request_received", category: :needs_action, actionable: true, admins_only: true,
                                        label: "A partner agency asked to work in your workspace",
                                        description: "Accept or decline it on Settings → Partner. Done once any " \
                                                     "admin answers.",
                                        tone: :action, icon: :building

        def relevant?(event) = event.subject&.pending?
        def group_key(event) = "agency_request:#{event.subject.id}"

        def params(event)
          { agency_name: event.subject.agency.name, company_name: event.company.name }
        end

        def title(notification)
          agency = strong(param(notification, :agency_name))
          if notification.resolved?
            return text(agency, "'s request was #{param(notification, :resolution) || 'answered'}")
          end

          text(agency, " asked to work in ", strong(param(notification, :company_name)))
        end

        def meta(_notification) = [ "Workspace admin", "Partner agency" ]
        def action_label(notification) = notification.resolved? ? nil : "Review"
      end

      class AttachmentChanged < Kind
        include ClientAdmins

        kind "agency.attachment_started", category: :personal, admins_only: true,
                                          label: "A partner agency started or stopped working with your workspace",
                                          setting: "agency.attachment", variant: "Started",
                                          tone: :info, icon: :building

        def params(event)
          { agency_name: event.subject.agency.name, company_name: event.company.name }
        end

        def title(notification)
          text(strong(param(notification, :agency_name)), " now works with ", strong(param(notification, :company_name)))
        end
      end

      class AttachmentEnded < AttachmentChanged
        kind "agency.attachment_ended", category: :personal, admins_only: true,
                                        label: "A partner agency started or stopped working with your workspace",
                                        setting: "agency.attachment", variant: "Ended", tone: :neutral, icon: :building

        def title(notification)
          text(strong(param(notification, :agency_name)), " no longer works with ",
               strong(param(notification, :company_name)))
        end
      end

      class PeopleChanged < Kind
        include ClientAdmins

        kind "agency.people_changed", category: :personal, admins_only: true,
                                      label: "A partner agency's people joined or left your workspace",
                                      tone: :info, icon: :users

        def params(event)
          { agency_name: event.subject.name, added: Array(event.data[:added]), removed: Array(event.data[:removed]) }
        end

        def title(notification)
          added = Array(param(notification, :added))
          removed = Array(param(notification, :removed))
          parts = []
          parts << "#{added.to_sentence} joined" if added.any?
          parts << "#{removed.to_sentence} left" if removed.any?
          text(strong(param(notification, :agency_name)), ": ", parts.join("; "))
        end
      end
    end
  end
end
