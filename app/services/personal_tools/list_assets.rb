# frozen_string_literal: true

module PersonalTools
  class ListAssets < Base
    tool do
      display_name "List Assets"
      description "List the assets accessible from a project."
      audience :user
      tags :resources
      read_only
      returns project_id: :integer, assets: [ "ToolOutputs::AssetRowResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::AssetsPolicy, project: project)
      assets = Asset.accessible_from_project(project).order(updated_at: :desc).limit(100)
      success(project_id: project.id, assets: ToolOutputs::AssetRowResource.new(assets).to_h)
    end
  end
end
