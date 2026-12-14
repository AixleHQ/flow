# frozen_string_literal: true

module Api
  module Client
    module V1
      # The person's Inbox (docs/design/notifications.md), in the companies the
      # sign-in reaches and with the items that belong to no company. The app
      # reloads the first page whenever the Inbox channel says it changed
      # (InboxChannel), so there is no sync cursor: `before` only pages back.
      class NotificationsController < Api::Client::ApplicationController
        DEFAULT_LIMIT = 50
        MAX_LIMIT = 100
        FILTERS = { "unread" => "unread", "needs_action" => "needs_action" }.freeze

        # @summary The Inbox, newest first, with its unread and needs-action counts
        # @auth [client_bearer]
        # @parameter filter(query) [String] `unread` or `needs_action`; every item when absent
        # @parameter company_id(query) [Integer] Only this company's items
        # @parameter project_id(query) [Integer] Only this project's items
        # @parameter before(query) [String] The `next_cursor` of the previous page
        # @parameter limit(query) [Integer] Items per page, 1 to 100 (default 50)
        # @response Inbox page(200) [Hash{ data: Array<Hash{ id: Integer, kind: String, category: String, text: String, details: Array<String>, quote: String, highlights: Array<Hash{ area: String, text: String }>, action_label: String, unread: Boolean, needs_action: Boolean, resolved: Boolean, archived: Boolean, count: Integer, occurred_at: String, company: Hash{ id: Integer, name: String }, project: Hash{ id: Integer, name: String }, url: String }>, meta: Hash{ unread: Integer, needs_action: Integer, next_cursor: String } }]
        def index
          scope = Notifications::Inbox.filtered(current_user, tab: tab, company_id: params[:company_id].presence,
                                                              project_id: params[:project_id].presence,
                                                              company_ids: reach_company_ids)
          scope = after_cursor(scope) if params[:before].present?
          items = scope.includes(:company).limit(limit + 1).to_a
          page = Notifications::Inbox.preload_quotes(items.first(limit))

          render json: {
            data: page.map { |notification| row(notification) },
            meta: {
              unread: Notifications::Inbox.unread_count(current_user, company_ids: reach_company_ids),
              needs_action: Notifications::Inbox.needs_action_count(current_user, company_ids: reach_company_ids),
              next_cursor: (cursor_for(page.last) if items.size > limit)
            }
          }
        end

        # @summary Mark an Inbox item read or unread, or archive it
        # @auth [client_bearer]
        # @parameter id(path) [!Integer] The item's id
        # @request_body The change [Hash{ read: Boolean, archived: Boolean }]
        # @response The item as it is now(200) [Hash{ data: Hash{ id: Integer, unread: Boolean, archived: Boolean } }]
        # @response A newer item about the same thing is unread already(409) [Hash{ error: String, message: String }]
        # @response Nothing to change(422) [Hash{ error: String, message: String }]
        def update
          notification = Notifications::Inbox.visible(current_user, company_ids: reach_company_ids).find(params[:id])
          read = flag(:read)
          archived = flag(:archived)
          if read.nil? && archived.nil?
            return render_error(:unprocessable_entity, "nothing_to_change", "Send `read`, `archived` or both")
          end
          if archived == false
            return render_error(:unprocessable_entity, "cannot_unarchive", "An archived item cannot be brought back")
          end

          notification.update!(changes_for(notification, read: read, archived: archived))
          Notifications.broadcast([ current_user.id ])
          render json: { data: row(Notifications::Inbox.preload_quotes([ notification ]).first) }
        rescue ActiveRecord::RecordNotUnique
          # Repeats collapse into the one unread item of their group, and a newer one is unread already.
          render_error(:conflict, "newer_unread", "A newer notification about this is already unread")
        end

        private

        def tab
          return "all" if params[:filter].blank?

          FILTERS.fetch(params[:filter].to_s) { raise BadRequest.new("invalid_filter", "filter is unread or needs_action") }
        end

        def limit
          @limit ||= params[:limit].present? ? params[:limit].to_i.clamp(1, MAX_LIMIT) : DEFAULT_LIMIT
        end

        # The cursor is the position of the page's last item in the Inbox order
        # (Notification.recent_first): newest occurrence first, then highest id.
        def cursor_for(notification)
          Base64.urlsafe_encode64("#{notification.last_occurred_at.utc.iso8601(6)},#{notification.id}", padding: false)
        end

        def after_cursor(scope)
          at, id = Base64.urlsafe_decode64(params[:before].to_s).split(",", 2)
          scope.where("(notifications.last_occurred_at, notifications.id) < (?, ?)", Time.iso8601(at.to_s), Integer(id))
        rescue ArgumentError, TypeError
          raise BadRequest.new("invalid_cursor", "before is not a cursor this API gave out")
        end

        def flag(name)
          return nil unless params.key?(name)

          case params[name]
          when true, "true" then true
          when false, "false" then false
          else raise BadRequest.new("invalid_#{name}", "#{name} is true or false")
          end
        end

        def changes_for(notification, read:, archived:)
          now = Time.current
          changes = {}
          changes[:read_at] = read ? (notification.read_at || now) : nil unless read.nil?
          if archived
            changes[:archived_at] = now
            changes[:read_at] = notification.read_at || now
          end
          changes
        end

        def project_name(notification)
          notification.params["project_name"] || notification.project&.name
        end

        def row(notification)
          kind = notification.kind_definition
          {
            id: notification.id, kind: notification.kind, category: kind.category.to_s,
            text: kind.title(notification).pluck(:text).join, details: kind.meta(notification),
            quote: notification.quote, highlights: kind.highlights(notification),
            action_label: kind.action_label(notification),
            unread: notification.unread?, needs_action: notification.needs_action?,
            resolved: notification.resolved?, archived: notification.archived_at.present?,
            count: notification.count, occurred_at: notification.last_occurred_at.iso8601,
            company: notification.company && { id: notification.company.id, name: notification.company.name },
            project: notification.project_id && { id: notification.project_id, name: project_name(notification) },
            url: absolute_url(kind.target_path(notification))
          }
        end
      end
    end
  end
end
