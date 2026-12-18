# frozen_string_literal: true

module ContextBuilders
  class BoardContext < Base
    # Past this a description is a spec, and a cut-down spec reads as the whole one,
    # so the agent gets a pointer to board_get_task instead of a truncated copy.
    DESCRIPTION_INLINE_LIMIT = 1500
    BOARD_TOOL_TAGS = %i[board board_supervision].freeze

    def applicable?
      board_task.present?
    end

    def build
      [
        section(
          tag: "board-context",
          priority: :important,
          content: build_board_context,
          position_hint: :top
        )
      ]
    end

    private

    def build_board_context
      task = board_task
      boards = task.boards.to_a
      column = task.board_column
      epic = parent_epic(task)

      lines = []
      lines << "## Board Task Context"
      lines << ""
      lines << "You are working on a specific task from the project board."
      lines << ""
      lines << "- **#{'Board'.pluralize(boards.size)}:** #{boards.map(&:name).join(', ')}" if boards.any?
      lines << "- **Task:** ##{task.number} #{task.title} (id: #{task.id})"
      lines << "- **Epic:** ##{epic.number} #{epic.title} (id: #{epic.id})" if epic
      lines << "- **Column:** #{column.name}" if column
      lines << "- **Priority:** #{task.priority}" if task.priority.present?
      lines << "- **Description:** #{task.description}" if inline_description?(task)
      lines << "- **Tags:** #{task.tags.join(', ')}" if task.tags.present?
      lines.concat(BoardFields::ContextLines.for(task))
      lines << "- **Assignee:** #{task.assignee.name} (id: #{task.assignee_id})" if task.assignee
      lines << ""
      lines << fetch_hint(task)
      lines.push("", Boards::Instructions.block(task.project)) if board_tools?

      lines.join("\n")
    end

    def inline_description?(task)
      task.description.present? && task.description.length <= DESCRIPTION_INLINE_LIMIT
    end

    def parent_epic(task)
      return if task.parent_task_id.blank?

      task.project.board_tasks.find_by(id: task.parent_task_id, task_type: :epic)
    end

    def board_tools?
      BOARD_TOOL_TAGS.flat_map { |tag| ::Tools::Registry.tagged(tag) }.any? { |definition| available_tool?(definition.name) }
    end

    def fetch_hint(task)
      if task.description.present? && !inline_description?(task)
        "The task's description and comments are not repeated here: read them with " \
          "`board_get_task` and `board_get_comments`."
      else
        "The task's comments are not repeated here: read them with `board_get_comments`."
      end
    end
  end
end
