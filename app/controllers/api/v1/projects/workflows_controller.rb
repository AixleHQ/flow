# frozen_string_literal: true

module Api
  module V1
    module Projects
      class WorkflowsController < ApplicationController
        def show
          workflow = Workflow.editable_for_project(current_project).find(params[:id])
          render json: WorkflowResource.new(workflow).to_h
        end

        def update
          workflow = current_project.workflows.active.find(params[:id])

          if WorkflowService.update(workflow: workflow, params: workflow_params, actor: version_actor,
                                    base_version: params[:base_version])
            render json: WorkflowResource.new(workflow).to_h
          else
            render_record_errors(workflow)
          end
        end

        def destroy
          workflow = current_project.workflows.active.find(params[:id])

          if workflow.has_active_runs?
            render_json_error(:unprocessable_content, "workflow_has_active_runs", "Cannot delete workflow with active runs")
            return
          end

          Versions.archive!(workflow, actor: version_actor)
          head :no_content
        end

        private

        def workflow_params
          params.require(:workflow).permit(:name, :description, config: {})
        end
      end
    end
  end
end
