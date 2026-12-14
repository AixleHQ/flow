# frozen_string_literal: true

module Api
  module Client
    module V1
      # One Inbox item. What it says comes from its kind (Notifications::Registry),
      # as on the Inbox page, flattened to the plain text an app shows.
      class NotificationResource < Api::Client::ApplicationResource
        attributes :id, :kind

        attribute :category do |notification|
          notification.kind_definition.category.to_s
        end

        attribute :text do |notification|
          notification.kind_definition.title(notification).pluck(:text).join
        end

        attribute :details do |notification|
          notification.kind_definition.meta(notification)
        end

        attributes :quote

        attribute :highlights do |notification|
          notification.kind_definition.highlights(notification)
        end

        attribute :action_label do |notification|
          notification.kind_definition.action_label(notification)
        end

        attribute :unread, &:unread?
        attribute :needs_action, &:needs_action?
        attribute :resolved, &:resolved?

        attribute :archived do |notification|
          notification.archived_at.present?
        end

        attributes :count

        # To the millisecond: an app that keeps how far it has read compares these, and two items
        # often come within one second.
        attribute :occurred_at do |notification|
          notification.last_occurred_at.iso8601(3)
        end

        attribute :company do |notification|
          company = notification.company
          company && { id: company.id, name: company.name }
        end

        attribute :project do |notification|
          next nil unless notification.project_id

          { id: notification.project_id, name: notification.params["project_name"] || notification.project&.name }
        end

        # The run an item is about, so an app can name its workflow in its own words.
        attribute :run do |notification|
          run_id = notification.params["run_id"]
          run_id && { id: run_id, workflow: notification.params["workflow_name"] }
        end

        attribute :url do |notification|
          absolute_url(notification.kind_definition.target_path(notification))
        end
      end
    end
  end
end
