# frozen_string_literal: true

module InternalTools
  module Concerns
    # A page agent runs without a workflow run, so the board tools would refuse it. The
    # ones its setup step gives it reach its page's own task only
    # (docs/design/interactive-pages.md §6.5).
    module PageTaskAccess
      private

      # @return [Array(BoardTask, nil), Array(nil, String)] the task, or why it is refused
      def page_agent_task
        page = Page.find_by(id: session.page_agent_page_id, project_id: session.project_id)
        task = page&.board_task
        return [ nil, "This page belongs to no task" ] unless task

        named = find_task(task.project.board_tasks.where(id: task.id), default_id: task.id)
        return [ nil, "A page's agent reaches only its page's task, ##{task.number}" ] unless named

        [ named, nil ]
      end
    end
  end
end
