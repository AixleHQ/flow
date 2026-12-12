# frozen_string_literal: true

module PersonalTools
  # `list_project_tools` names a project's tools. This returns one custom tool
  # the way update_custom_tool changes it, so a caller sees what it is about to
  # replace, and whether sessions are served the tool at all.
  class GetCustomTool < Base
    tool do
      display_name "Get Custom Tool"
      description "Return one custom tool in full: image, command, input schema, required config items, its " \
                  "files (text inline, binaries by size and SHA-256) and current_version_number to pass to " \
                  "update_custom_tool as base_version. `digest_intact: false` means the tool's definition " \
                  "or files were changed past validation and sessions are not served it until it is saved again."
      audience :user
      tags :resources
      read_only
      param :project_id, type: :integer, description: "Project id.", required: true
      param :tool_id, type: :integer, description: "Tool id (see list_project_tools).", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::ToolsPolicy, project: project)
      tool = project.tools.db_source.not_deleted.includes(:tool_files).find_by(id: params[:tool_id])
      return error("Custom tool not found in this project") unless tool

      success(id: tool.id, name: tool.name, display_name: tool.display_name, description: tool.description,
              enabled: tool.enabled, docker_image: tool.docker_image, docker_image_digest: tool.docker_image_digest,
              command: tool.command, input_schema: tool.input_schema,
              required_config_items: tool.required_config_items,
              missing_config_items: missing_config_items(tool, project),
              files: tool.tool_files.sort_by(&:path).map { |file| file_row(file) },
              current_version_number: tool.current_version_number, digest_intact: tool.definition_digest_intact?)
    end

    private

    # A name with no config item behind it reaches the container as nothing at
    # all (ContainerStrategies::CustomToolStrategy skips it), so it is named.
    def missing_config_items(tool, project)
      tool.required_config_items - ConfigItem.visible_for_project(project).pluck(:name)
    end

    def file_row(file)
      return { path: file.path, binary: false, size: file.content.to_s.bytesize, content: file.content } \
        unless file.binary?

      { path: file.path, binary: true, size: file.file.size, mime_type: file.file.mime_type,
        sha256: file.file.metadata["sha256"] }
    end
  end
end
