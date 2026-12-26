# frozen_string_literal: true

module PersonalTools
  class CreateCustomTool < Base
    include CustomToolFiles

    tool do
      display_name "Create Custom Tool"
      description "Create a custom (docker-image) tool in a project, with its files and the config items it needs."
      audience :user
      tags :resources
      param :project_id, type: :integer, description: "Project id.", required: true
      param :name, type: :string, description: "Tool name (lowercase identifier).", required: true
      param :display_name, type: :string, description: "Human-readable name.", required: true
      param :docker_image, type: :string, description: "Docker image the tool runs.", required: true
      param :description, type: :string, description: "What the tool does."
      param :command, type: :string, description: "Shell command, run with /bin/sh -c. The tool's parameters also arrive as " \
                                    "upper-cased environment variables; a {{param}} placeholder pastes a value " \
                                    "in unescaped."
      param :input_schema, type: :object, description: "JSON Schema for the tool's parameters: `type: object` at the root, " \
                                         "each parameter an object under `properties`."
      param :required_config_items, type: :array, items: { type: "string" },
                                    description: CustomToolFiles::REQUIRED_CONFIG_ITEMS_DESCRIPTION
      param :files, type: :array, items: CustomToolFiles::FILES_ITEMS, description: CustomToolFiles::FILES_DESCRIPTION
    end

    ATTRS = %w[name display_name docker_image description command input_schema].freeze

    def execute
      project = find_project!
      authorize!(project, :create?, policy: Web::Company::Projects::ToolsPolicy, project: project)
      tool = project.tools.new(params.slice(*ATTRS).compact)
      tool.required_config_items = params[:required_config_items] unless params[:required_config_items].nil?
      files = tool_files_attributes(tool, project)
      tool.tool_files_attributes = files if files
      Versions.save!(tool, actor: version_actor) { tool.save! }
      success(id: tool.id, name: tool.name, display_name: tool.display_name, source: tool.source)
    rescue CustomToolFiles::Invalid => e
      error(e.message)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to create tool: #{e.message}")
    end
  end
end
