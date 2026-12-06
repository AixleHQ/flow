# frozen_string_literal: true

module Admin
  # Super admins take any page off the pages domain (docs/design/interactive-pages.md
  # §6.4): it stops being served and its agent stops. Each takedown is audited.
  class PagesController < Admin::ApplicationController
    def take_down
      page = requested_resource
      reason = params[:reason].to_s.strip.presence || "Taken down by an operator"
      page.update!(taken_down_at: Time.current, taken_down_reason: reason.truncate(500))
      Pages::Agent.stop(page)
      Pages::Events.state(page)
      audit!(page, "page_taken_down", "#{true_user.email} took page #{page.public_id} down: #{reason}")
      redirect_to admin_page_path(page), notice: "Page taken down."
    end

    def restore
      page = requested_resource
      page.update!(taken_down_at: nil, taken_down_reason: nil)
      Pages::Events.state(page)
      audit!(page, "page_restored", "#{true_user.email} restored page #{page.public_id}")
      redirect_to admin_page_path(page), notice: "Page restored."
    end

    def default_sorting_attribute
      :id
    end

    def default_sorting_direction
      :desc
    end

    private

    def audit!(auditable, action, comment)
      Audit.create!(auditable:, action:, comment:, user: true_user, audited_changes: {},
                    remote_address: request.remote_ip, request_uuid: request.uuid)
    end
  end
end
