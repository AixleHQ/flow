# frozen_string_literal: true

module PersonalTools
  class ListConfigItems < Base
    tool do
      display_name "List Config Items"
      description "List a project's config items (env vars and secrets). Secret VALUES are never returned — only masked."
      audience :user
      tags :resources
      read_only
      returns project_id: :integer, config_items: [ "ToolOutputs::ConfigItemRowResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::ConfigItemsPolicy, project: project)
      items = project.config_items.limit(100)
      success(project_id: project.id, config_items: ToolOutputs::ConfigItemRowResource.new(items).to_h)
    end
  end
end
