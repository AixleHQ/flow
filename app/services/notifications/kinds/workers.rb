# frozen_string_literal: true

module Notifications
  module Kinds
    module Workers
      class HeldUp < Kind
        HOLDERS_SHOWN = 3

        kind ::WorkerQueueNotice::KIND, category: :needs_action, actionable: true, admins_only: true,
                                        label: "Sessions wait behind an interactive session",
                                        description: "Every worker is busy, sessions have waited 15 minutes, and " \
                                                     "an interactive session holds a worker. Done once the queue " \
                                                     "moves on.",
                                        tone: :action, icon: :clock

        def recipient_ids(event)
          CompanyMembership.active.administering.where(company_id: event.company.id).pluck(:user_id)
        end

        def relevant?(event) = !::WorkerQueueNotice.told?(event.company)
        def group_key(event) = "workers_held_up:#{event.company.id}"
        def params(event) = event.data.slice(:waiting, :longest_wait, :workers, :holders)

        def title(notification)
          return text("No session waits behind an interactive session any more") if notification.resolved?

          text(*waiting(notification), busy(notification), *holders(notification))
        end

        def meta(_notification) = [ "Workspace admin" ]
        def action_label(notification) = notification.resolved? ? nil : "Open Workers"
        def target_path(notification) = company_workers_path(company_slug: company_slug(notification))

        private

        def waiting(notification)
          longest = duration(param(notification, :longest_wait))
          count = param(notification, :waiting)
          return [ strong("1 session"), " has waited #{longest} for a worker. " ] if count == 1

          [ strong("#{count} sessions"), " wait for a worker, the longest for #{longest}. " ]
        end

        def busy(notification)
          workers = param(notification, :workers)
          workers == 1 ? "The only worker is busy. " : "All #{workers} workers are busy. "
        end

        def holders(notification)
          all = param(notification, :holders)
          shown = all.first(HOLDERS_SHOWN).flat_map do |holder|
            [ ", ", strong(holder["name"]), "#{' (page agent)' if holder['page_agent']} for #{duration(holder['held'])}" ]
          end
          more = all.size - HOLDERS_SHOWN
          [ lead(all.size, param(notification, :workers)), *shown.drop(1), *(" and #{more} more" if more.positive?) ]
        end

        def lead(held, workers)
          return "Interactive sessions hold #{held}: " if held > 1

          "An interactive session holds #{workers == 1 ? 'it' : 'one'}: "
        end

        def duration(minutes)
          minutes < 60 ? "#{minutes} min" : "#{minutes / 60} h #{minutes % 60} min"
        end
      end
    end
  end
end
