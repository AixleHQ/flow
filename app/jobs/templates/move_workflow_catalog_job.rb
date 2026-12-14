# frozen_string_literal: true

module Templates
  # Moves every workflow of the old Workflow Catalog into its company's templates, once
  # (docs/design/company-templates.md §8). Running it again changes nothing: a workflow that
  # already has a template is skipped. Goes, with the workflows' published_at, one release later.
  class MoveWorkflowCatalogJob < ApplicationJob
    queue_as :default

    Outcome = Struct.new(:workflow_id, :status, :template_id, :name, :reasons, keyword_init: true)

    def perform
      outcomes = published.find_each.map { |workflow| move(workflow) }
      Rails.logger.info("[Templates::MoveWorkflowCatalogJob] #{outcomes.map(&:status).tally}")
      outcomes
    end

    private

    def published
      Workflow.where.not(published_at: nil).where(scope_type: "Project", deleted_at: nil, draft_of_id: nil).order(:id)
    end

    def move(workflow)
      project = Project.find_by(id: workflow.scope_id)
      return Outcome.new(workflow_id: workflow.id, status: :skipped, reasons: [ "project is gone" ]) unless project
      if (done = moved_already(workflow, project))
        return Outcome.new(workflow_id: workflow.id, status: :skipped, template_id: done.id, name: done.name)
      end
      # Everyone in the company sees a company template; the catalog showed this workflow
      # only to those who could open its project.
      if Project::HIDING_VISIBILITIES.include?(project.visibility.to_s)
        return refuse(workflow, project, [ "#{project.name} is not open to the whole company: publish it again if everyone should see it" ])
      end

      publisher = publisher_for(workflow, project, workflow.name)
      result = publisher.preview
      return refuse(workflow, project, result.errors) if result.errors.any?

      template = publisher.publish!(confirm: nil)
      template.update_columns(created_at: workflow.published_at)
      Outcome.new(workflow_id: workflow.id, status: :moved, template_id: template.id, name: template.name)
    rescue Publisher::Error => e
      return refuse(workflow, project, [ e.message ]) unless e.message.start_with?("A template named")

      renamed(workflow, project)
    end

    # Two projects of a company published workflows of the same name.
    def renamed(workflow, project)
      template = publisher_for(workflow, project, "#{workflow.name} (#{project.name})").publish!(confirm: nil)
      template.update_columns(created_at: workflow.published_at)
      Outcome.new(workflow_id: workflow.id, status: :renamed, template_id: template.id, name: template.name)
    rescue Publisher::Error => e
      refuse(workflow, project, [ e.message ])
    end

    def publisher_for(workflow, project, name)
      Publisher.new(owner: project.company, project: project, user: nil, published_by: workflow.published_by,
                    name: name, summary: workflow.description.to_s.squish.truncate(300).presence,
                    selection: { workflow_ids: [ workflow.id ] })
    end

    def moved_already(workflow, project)
      CatalogTemplate.where(company_id: project.company_id, source_project_id: project.id)
                     .find { |template| template.source_selection["workflow_ids"] == [ workflow.id ] }
    end

    def refuse(workflow, project, reasons)
      Notifications.publish("company_template.not_moved", subject: workflow, project: project,
                                                         recipient_ids: recipients(workflow, project), reasons: reasons)
      Outcome.new(workflow_id: workflow.id, status: :refused, reasons: reasons)
    end

    # The publisher, or the company's owners and admins once the publisher has left it.
    def recipients(workflow, project)
      members = CompanyMembership.active.where(company_id: project.company_id)
      return [ workflow.published_by_id ] if workflow.published_by_id && members.exists?(user_id: workflow.published_by_id)

      members.administering.pluck(:user_id)
    end
  end
end
