# frozen_string_literal: true

module InternalTools
  class BoardAddComment < Base
    include Concerns::PageTaskAccess

    tool do
      display_name "Board Add Comment"
      description "Add an agent comment to a task on the current board. Markdown is supported in the body field " \
                  "(bold, italic, code blocks, lists, links, tables, etc.). Returns the comment's url: a link that " \
                  "opens the task on this comment, to share it (in Slack, say)."
      tags :board
      input_schema({
        type: "object",
        required: %w[body],
        properties: {
          body: {
            type: "string",
            description: "Comment body. Markdown is supported (e.g. **bold**, `code`, lists, headings, links). " \
                         "#{TaskComments::Mentions::SYNTAX} Ids come from board_list_members. A mention puts the " \
                         "question in their Inbox and stays open until they reply in its thread."
          },
          reply_to: {
            type: "integer",
            description: "Optional id of a comment on the task (from board_get_comments, or a question's " \
                         "comment_id from board_list_mentions): the new comment replies in that comment's thread."
          },
          tags: {
            type: "array",
            items: {
              type: "string"
            },
            description: "Optional comment tags"
          },
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          }
        }
      })
    end

    def execute
      if session&.page_agent?
        task, refusal = page_agent_task
        return error(refusal) unless task

        board = task.board
      else
        require_workflow_context!
        board = BoardContextResolver.resolve(session)
        return error("No board available in current context") unless board

        task = find_task(board.board_tasks)
        return error(task_not_found) unless task
      end

      author = session_user
      return error("Cannot determine comment author") unless author

      comment = task.task_comments.build(
        body: params[:body],
        author: author,
        author_type: :agent,
        tags: params[:tags] || [],
        parent_id: params[:reply_to]
      )
      return error("Failed to add comment: #{comment.errors.full_messages.to_sentence}") unless comment.save

      board.touch
      TaskComments::Mentions.sync(comment, actor: nil, agent_name: agent_label)
      TaskService.announce_comment(comment, actor: nil, agent_name: agent_label)

      success({
        id: comment.id,
        url: TaskCommentLink.url(comment, task: task),
        body: comment.body.truncate(200),
        tags: comment.tags,
        parent_id: comment.parent_id,
        mentions: comment.mentions.map(&:label)
      }.to_json)
    end
  end
end
