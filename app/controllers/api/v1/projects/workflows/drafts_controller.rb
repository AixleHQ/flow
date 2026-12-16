# frozen_string_literal: true

module Api
  module V1
    module Projects
      module Workflows
        # A workflow's draft (docs/design/workflow-drafts.md), addressed through the
        # live workflow: open it (optionally with the builder's unsaved Save as its
        # first change), see what applying it would change, apply it, discard it.
        # The draft itself is edited through the workflow endpoints, by its own id.
        class DraftsController < Workflows::ApplicationController
          def create
            aggregate = params[:aggregate].present? ? AggregatesController.permitted(params) : nil
            existing = current_workflow.open_draft
            draft = WorkflowDrafts.open!(current_workflow, actor: version_actor, aggregate: aggregate)
            render json: { draftId: draft.id, url: draft_company_project_workflow_path(current_project, current_workflow, **page_slug) },
                   status: draft == existing ? :ok : :created
          rescue WorkflowDrafts::Error => e
            render_refusal(:unprocessable_entity, "draft_refused", e.message, legacy_as: :errors)
          rescue WorkflowAggregateSave::Invalid => e
            render_refusal(:unprocessable_entity, "workflow_invalid", e.message, legacy_as: :errors)
          end

          # The snapshots are verbatim (snake_case keys), as EntityVersionDetailResource sends them.
          def changes
            result = WorkflowDrafts.changes(open_draft)
            render json: {
              live: result[:live], draft: result[:draft], references: result[:references],
              liveVersionNumber: result[:live_version_number], baseVersionNumber: result[:base_version_number],
              draftVersionNumber: result[:draft_version_number]
            }
          end

          def apply
            overwrite = ActiveModel::Type::Boolean.new.cast(params[:overwrite]) || false
            version = WorkflowDrafts.apply!(open_draft, actor: version_actor, overwrite: overwrite)
            render json: {
              currentVersionNumber: current_workflow.reload.current_version_number,
              versionCreated: version.present?,
              url: builder_company_project_workflow_path(current_project, current_workflow, **page_slug)
            }
          rescue WorkflowDrafts::LiveChanged => e
            render_api_error(:conflict, "live_changed", e.message,
                             details: { baseVersionNumber: e.base_version, liveVersionNumber: e.live_version },
                             legacy: { error: e.message, baseVersionNumber: e.base_version,
                                       liveVersionNumber: e.live_version })
          rescue WorkflowAggregateSave::Invalid => e
            render_refusal(:unprocessable_entity, "workflow_invalid", e.message, legacy_as: :errors)
          end

          def destroy
            WorkflowDrafts.discard!(open_draft, actor: version_actor)
            render json: { url: builder_company_project_workflow_path(current_project, current_workflow, **page_slug) }
          end

          private

          # An API path names no company, so the page link takes the project's, not the
          # session's last one.
          def page_slug = { company_slug: current_project.company.slug }

          def open_draft
            current_workflow.open_draft or raise ActiveRecord::RecordNotFound
          end
        end
      end
    end
  end
end
