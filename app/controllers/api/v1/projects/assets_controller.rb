# frozen_string_literal: true

module Api
  module V1
    module Projects
      class AssetsController < ApplicationController
        def create
          asset = find_or_initialize_asset(current_project)
          version = asset.versions.build(version_params)
          version.uploaded_by = current_user
          version.source = :upload

          ActiveRecord::Base.transaction do
            asset.save!
            version.save!
          end

          render json: AssetResource.new(asset).to_h, status: :created
        end

        def destroy
          asset = current_project.assets.find(params[:id])
          asset.soft_delete!
          render json: { id: asset.id }, status: :ok
        end

        # @summary Stop sharing an asset publicly: its link stops working, and sharing again makes a new one
        def unshare
          asset = current_project.assets.find(params[:id])
          asset.unshare!
          render json: AssetResource.new(asset).to_h
        end

        # @summary Move an asset to a different folder
        def update
          asset = current_project.assets.active.find(params[:id])
          if asset.update(folder: update_params[:folder].presence)
            render json: AssetResource.new(asset).to_h
          else
            render_record_errors(asset, legacy_as: :error)
          end
        end

        # @summary Bulk-move or bulk-delete assets (the Assets folder view's multi-select bar)
        def bulk_actions
          return render_bad_request("missing_parameter", "action_type is required") if params[:action_type].blank?
          unless AssetBulkService::BULK_ACTIONS.include?(params[:action_type])
            return render_bad_request("unknown_action", "Unknown action")
          end

          asset_ids = Array(params[:asset_ids]).map(&:to_i)
          return render_bad_request("missing_parameter", "asset_ids is required") if asset_ids.empty?

          result = AssetBulkService.new(scope: current_project, actor: current_user)
                                    .call(action: params[:action_type], asset_ids: asset_ids, folder: params[:folder])
          render json: DeepKeyCamelizer.call(result)
        end

        # @summary Download a project asset file
        def download
          asset = Asset.accessible_from_project(current_project).find(params[:id])
          version = asset.resolve_version(params[:version])
          disposition = params[:inline] ? ::ContentDisposition.inline(asset.name)
                                        : ::ContentDisposition.attachment(asset.name)
          redirect_to_file_url(version, disposition)
        end

        private

        def render_bad_request(code, message)
          render_api_error(:bad_request, code, message, legacy: { error: message })
        end

        def update_params
          params.require(:asset).permit(:folder)
        end

        def redirect_to_file_url(version, disposition)
          url = version.file_url(response_content_disposition: disposition)
          redirect_to url, allow_other_host: true # brakeman:ignore — Shrine-generated URL, not user input
        end

        # Name alone does not identify an asset — uniqueness is per (scope, folder), so the
        # lookup has to carry the folder too. Matching on name only made an upload into a
        # different folder *move* the existing asset instead of creating a new one.
        def find_or_initialize_asset(scope)
          folder = Asset.normalize_folder(asset_params[:folder])
          asset = scope.assets.find_or_initialize_by(name: asset_params[:name], folder: folder) do |a|
            a.created_by = current_user
          end
          asset.restore! if asset.persisted? && asset.deleted?
          asset.assign_attributes(asset_params.except(:name, :folder))
          asset
        end

        def asset_params
          params.require(:asset).permit(:name, :folder, :public, tags: [])
        end

        def version_params
          params.require(:asset).permit(:content_type, file: {})
        end
      end
    end
  end
end
