# frozen_string_literal: true

module Admin
  # Per-project exceptions to a project-scoped feature flag, set by platform
  # staff only: company and project admins never see or change flags.
  class FeatureFlagProjectOverridesController < Admin::ApplicationController
    VALUES = { "on" => true, "off" => false }.freeze

    rescue_from FeatureFlags::WriteRefused do |error|
      redirect_to flag_page, alert: error.message, status: :see_other
    end

    def create
      project = Project.find_by(id: params[:project_id])
      FeatureFlags::Admin.set_project_override(key, project, VALUES[params[:value]], **write_context)

      redirect_to flag_page, notice: "#{project.name} now has #{key} #{params[:value]}.", status: :see_other
    end

    def destroy
      project = Project.find(params[:project_id])
      FeatureFlags::Admin.remove_project_override(key, project, **write_context)

      redirect_to flag_page, notice: "Override for #{project.name} removed.", status: :see_other
    end

    private

    def key = params[:feature_flag_key]

    def flag_page
      FeatureFlags.registry.declared?(key) ? admin_feature_flag_path(key) : admin_feature_flags_path
    end

    def write_context = { actor: true_user, reason: params[:reason], request: request }
  end
end
