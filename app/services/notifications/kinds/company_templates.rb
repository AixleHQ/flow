# frozen_string_literal: true

module Notifications
  module Kinds
    module CompanyTemplates
      # A workflow of the old Workflow Catalog that could not become a company template
      # (docs/design/company-templates.md §8). Sent once, when the release moves the catalog.
      class NotMoved < Kind
        kind "company_template.not_moved", category: :personal,
                                           label: "A workflow you shared could not become a company template",
                                           tone: :danger, icon: :x

        def recipient_ids(event) = Array(event.data[:recipient_ids])

        def params(event)
          workflow = event.subject
          { workflow_name: workflow.name, project_name: event.project&.name, reasons: Array(event.data[:reasons]).first(5) }
        end

        def title(notification)
          text("Workflow ", strong(param(notification, :workflow_name)),
               " was not moved to Company templates")
        end

        def meta(notification) = [ project_name(notification), *Array(param(notification, :reasons)) ].compact

        def action_label(_notification) = "Open the workflow"

        def target_path(notification)
          return nil unless notification.project_id && notification.subject_id

          builder_company_project_workflow_path(notification.project_id, notification.subject_id,
                                                company_slug: company_slug(notification))
        end
      end
    end
  end
end
