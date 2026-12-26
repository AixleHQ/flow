# frozen_string_literal: true

module PersonalTools
  class UpdateCustomTool < Base
    include CustomToolFiles

    tool do
      display_name "Update Custom Tool"
      description "Update a custom tool's fields, files and required config items. Read it with get_custom_tool " \
                  "first and pass its current_version_number as base_version. Platform tools cannot be edited."
      audience :user
      tags :resources
      param :project_id, type: :integer, description: "Project id.", required: true
      param :tool_id, type: :integer, description: "Tool id.", required: true
      param :display_name, type: :string, description: "Name."
      param :docker_image, type: :string, description: "Docker image."
      param :description, type: :string, description: "Description."
      param :command, type: :string, description: "Shell command, run with /bin/sh -c. The tool's parameters also arrive as " \
                                    "upper-cased environment variables; a {{param}} placeholder pastes a value " \
                                    "in unescaped."
      param :enabled, type: :boolean, description: "Enabled flag."
      param :input_schema, type: :object, description: "JSON Schema: `type: object` at the root, each parameter an object under `properties`."
      param :required_config_items, type: :array, items: { type: "string" },
                                    description: CustomToolFiles::REQUIRED_CONFIG_ITEMS_DESCRIPTION
      param :files, type: :array, items: CustomToolFiles::FILES_ITEMS, description: CustomToolFiles::FILES_DESCRIPTION
      param :base_version, type: :integer, description: "The version you read (current_version_number). A newer one means someone else saved since, and the update is refused."
    end

    ATTRS = %w[display_name docker_image description command enabled input_schema required_config_items].freeze

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::ToolsPolicy, project: project)
      tool = project.tools.db_source.not_deleted.find_by(id: params[:tool_id])
      return error("Custom tool not found in this project") unless tool

      attrs = params.slice(*ATTRS).reject { |_, v| v.nil? }
      files = tool_files_attributes(tool, project)
      attrs["tool_files_attributes"] = files if files
      return error("No fields to update") if attrs.empty?

      Versions.save!(tool, actor: version_actor, base_version: base_version) { tool.update!(attrs) }
      success(id: tool.id, name: tool.name, updated_fields: attrs.keys.map { |key| key == "tool_files_attributes" ? "files" : key },
              current_version_number: tool.current_version_number)
    rescue CustomToolFiles::Invalid => e
      error(e.message)
    rescue ActiveRecord::RecordInvalid => e
      error("Failed to update tool: #{e.message}")
    end
  end
end
