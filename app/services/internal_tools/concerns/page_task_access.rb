# frozen_string_literal: true

module InternalTools
  module Concerns
    # A page agent runs without a workflow run, so the board tools would refuse it. It
    # reaches its page's own task only, and only as far as the page's task access allows
    # (docs/design/interactive-pages.md §6.5): read for none of it, comment to add comments.
    module PageTaskAccess
      private

      # @param need [Symbol] :read or :comment
      # @return [Array(BoardTask, nil), Array(nil, String)] the task, or why it is refused
      def page_agent_task(need)
        page = Page.find_by(id: session.page_agent_page_id, project_id: session.project_id)
        task = page&.board_task
        return [ nil, "This page belongs to no task" ] unless task

        allowed = need == :comment ? page.task_access_comment? : !page.task_access_none?
        unless allowed
          return [ nil, "This page's settings do not let its agent #{need == :comment ? 'comment on' : 'read'} its task" ]
        end

        named = find_task(task.board.board_tasks.where(id: task.id), default_id: task.id)
        return [ nil, "A page's agent reaches only its page's task, ##{task.number}" ] unless named

        [ named, nil ]
      end
    end
  end
end
