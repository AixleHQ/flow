# frozen_string_literal: true

module InternalTools
  class BoardManageTags < Base
    tool do
      display_name "Board Manage Tags"
      description "Add or remove a tag on a task or comment of the current project."
      tags :board
      input_schema({
        type: "object",
        required: %w[action entity_type entity_id tag],
        properties: {
          tag: {
            type: "string",
            description: "Tag value"
          },
          action: {
            enum: %w[add remove],
            type: "string",
            description: "Whether to add or remove the tag"
          },
          entity_id: {
            type: "integer",
            description: "Target task or comment ID"
          },
          entity_type: {
            enum: %w[task comment],
            type: "string",
            description: "Entity type to modify"
          }
        }
      })
    end

    ALLOWED_ACTIONS = %w[add remove].freeze
    ALLOWED_ENTITY_TYPES = %w[task comment].freeze

    def execute
      require_workflow_context!

      return error("action must be 'add' or 'remove'") unless params[:action].in?(ALLOWED_ACTIONS)
      return error("entity_type must be 'task' or 'comment'") unless params[:entity_type].in?(ALLOWED_ENTITY_TYPES)
      return error("tag is required") if params[:tag].blank?

      entity = find_entity
      return entity if entity.is_a?(Hash)

      TaskService.change_tag(entity: entity, tag: params[:tag], action: params[:action],
                             actor: session_user, actor_type: :agent)

      success({ entity_type: params[:entity_type], entity_id: entity.id, tags: entity.tags }.to_json)
    end

    private

    def find_entity
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      case params[:entity_type]
      when "task"
        task = project.board_tasks.find_by(id: params[:entity_id])
        task || error("Task not found in this project")
      when "comment"
        comment = TaskComment.joins(:board_task).where(board_tasks: { project_id: project.id }).find_by(id: params[:entity_id])
        comment || error("Comment not found in this project")
      end
    end
  end
end
