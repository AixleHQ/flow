# frozen_string_literal: true

module InternalTools
  class BoardGetComments < Base
    include Concerns::PageTaskAccess

    tool do
      display_name "Board Get Comments"
      description "List comments for a task of the current project, newest first, with optional tag or " \
                  "author-type filters and a limit. Each comment carries its url: a link that opens the task on " \
                  "that comment; its parent_id: the comment that starts its thread (null for a thread's first " \
                  "comment); and its mentions: who it asks and whether they have answered."
      tags :board
      input_schema({
        type: "object",
        required: [],
        properties: {
          tag: {
            type: "string",
            description: "Optional tag filter"
          },
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          },
          author_type: {
            enum: %w[human agent system user],
            type: "string",
            description: "Optional author type filter; user is a legacy alias for human"
          },
          limit: {
            type: "integer",
            description: "Return only the newest N comments (default: all)"
          }
        }
      })
    end

    def execute
      if session&.page_agent?
        task, refusal = page_agent_task
        return error(refusal) unless task
      else
        require_workflow_context!
        project = BoardContextResolver.project(session)
        return error("No project in the current context") unless project

        task = find_task(project.board_tasks)
        return error(task_not_found) unless task
      end

      comments = task.task_comments.with_details.order(created_at: :desc)
      comments = comments.with_tag(params[:tag]) if params[:tag].present?
      author_type = params[:author_type] == "user" ? "human" : params[:author_type]
      comments = comments.by_author_type(author_type) if author_type.present?
      comments = comments.limit(params[:limit].to_i) if params[:limit].to_i.positive?

      result = comments.map do |c|
        TaskCommentResource.new(c, params: { snake_keys: true }).to_h.merge("url" => TaskCommentLink.url(c, task: task))
      end
      success(result.to_json)
    end
  end
end
