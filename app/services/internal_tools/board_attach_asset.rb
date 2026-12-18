# frozen_string_literal: true

module InternalTools
  class BoardAttachAsset < Base
    tool do
      display_name "Board Attach Asset"
      description "Attach a file to a board task by reading it from a path inside the running container."
      tags :board
      input_schema({
        type: "object",
        required: %w[name file_path],
        properties: {
          name: {
            type: "string",
            description: "Attachment filename"
          },
          tags: {
            type: "array",
            items: {
              type: "string"
            },
            description: "Optional asset tags"
          },
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          },
          file_path: {
            type: "string",
            description: "Path inside the running container to upload"
          }
        }
      })
    end

    def execute
      require_workflow_context!
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      task = find_task(project.board_tasks)
      return error(task_not_found) unless task

      file_data = resolve_file_data
      return file_data if file_data.is_a?(Hash) && file_data[:exit_code]

      author = session_user
      return error("Cannot determine asset author") unless author

      filename = params[:name]
      io = StringIO.new(file_data)
      io.define_singleton_method(:original_filename) { filename }
      uploaded_file = TaskAssetUploader.upload(io, :store)

      asset = TaskService.add_asset(
        task: task,
        params: { name: params[:name], tags: params[:tags] || [], file_data: uploaded_file.to_json },
        actor: author, actor_type: :agent
      )
      return error("Failed to attach asset: #{asset.errors.full_messages.to_sentence}") unless asset.persisted?

      BoardRefresh.request_columns(task.board_column_id)

      success({ id: asset.id, name: asset.name }.to_json)
    end

    private

    def resolve_file_data
      if params[:file_path].present?
        read_file_from_container(params[:file_path])
      else
        error("file_path is required")
      end
    end

    def read_file_from_container(path)
      container_id = session.container_id
      return error("No container available to read file from") unless container_id.present?

      content = ContainerRuntime.for_session(session).read_file(container_id, path)
      return error("File not found in container: #{path}") unless content

      content
    end
  end
end
