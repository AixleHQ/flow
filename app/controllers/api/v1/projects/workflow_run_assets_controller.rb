# frozen_string_literal: true

module Api
  module V1
    module Projects
      class WorkflowRunAssetsController < ApplicationController
        def index
          workflow_run = current_project.workflow_runs.find(params[:workflow_run_id])
          assets = workflow_run.workflow_run_assets.includes(:produced_by_step_run)
          render json: assets.map { |a| WorkflowRunAssetResource.new(a).to_h }
        end

        # @summary Export a workflow run asset to project assets
        def export
          workflow_run = current_project.workflow_runs.find(params[:workflow_run_id])
          asset = workflow_run.workflow_run_assets.find(params[:id])

          result = AssetExportService.new(asset, project: current_project, user: current_user)
                     .export!(folder: export_params[:folder], public: export_params[:public] == true)

          render json: AssetResource.new(result[:asset]).to_h, status: :created
        end

        # @summary Download a workflow run asset file
        def download
          workflow_run = current_project.workflow_runs.find(params[:workflow_run_id])
          asset = workflow_run.workflow_run_assets.find(params[:id])

          unless asset.file
            return render_api_error(:not_found, "file_not_available", "File not available",
                                    legacy: { error: "File not available" })
          end

          redirect_to asset.file.url, allow_other_host: true
        end

        # @summary Stop sharing a workflow run asset publicly
        def unshare
          workflow_run = current_project.workflow_runs.find(params[:workflow_run_id])
          asset = workflow_run.workflow_run_assets.find(params[:id])
          asset.unshare!
          render json: WorkflowRunAssetResource.new(asset).to_h
        end

        # @summary Delete a workflow run asset and its stored file
        def destroy
          workflow_run = current_project.workflow_runs.find(params[:workflow_run_id])
          asset = workflow_run.workflow_run_assets.find(params[:id])

          # A running run hands its outputs to the steps after it.
          unless workflow_run.ended?
            message = "Files can be deleted once the run has ended"
            return render_api_error(:unprocessable_entity, "run_not_ended", message, legacy: { error: message })
          end

          asset.destroy!
          head :no_content
        end

        # @summary Export all workflow run assets to project assets
        def export_all
          workflow_run = current_project.workflow_runs.find(params[:workflow_run_id])
          assets = workflow_run.workflow_run_assets

          exported = assets.map do |wra|
            AssetExportService.new(wra, project: current_project, user: current_user)
              .export!(folder: export_params[:folder])
          end

          render json: { exported_count: exported.size }, status: :created
        end

        private

        def export_params
          params.permit(:folder, :public)
        end
      end
    end
  end
end
