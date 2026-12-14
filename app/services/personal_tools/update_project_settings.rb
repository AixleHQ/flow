# frozen_string_literal: true

module PersonalTools
  class UpdateProjectSettings < Base
    tool do
      display_name "Update Project Settings"
      description "Update a project's name, description, artifacts language, state or visibility."
      audience :user
      tags :resources
      param :project_id, type: :integer, description: "Project id.", required: true
      param :name, type: :string, description: "Project name."
      param :description, type: :string, description: "Project description."
      param :preferred_artifacts_language, type: :string, description: "Artifacts language."
      param :state, type: :string, description: "Project state."
      param :visibility, type: :string, enum: Project::VISIBILITIES,
                         description: "Who sees the project besides its owner and members: company_admins, " \
                                      "company_owners or private. Only the project's owner may change it, and a " \
                                      "project with members cannot become private."
    end

    ATTRS = %w[name description preferred_artifacts_language state visibility].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::SettingsPolicy, project: project)
      attrs = params.slice(*ATTRS).reject { |_, v| v.nil? }
      return error("No fields to update") if attrs.empty?
      if attrs.key?("visibility") && attrs["visibility"] != project.visibility.to_s && !may_change_visibility?(project)
        return error("Only the project's owner can change who sees it")
      end

      project.update!(attrs)
      success(id: project.id, name: project.name, updated_fields: attrs.keys)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to update project: #{e.message}")
    end

    private

    def may_change_visibility?(project)
      Web::Company::Projects::SettingsPolicy.new(ProjectContext.new(user, {}, project: project), project).change_visibility?
    end
  end
end
