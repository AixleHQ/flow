# frozen_string_literal: true

module Boards
  # The Boards block of an agent's instructions and of the "column required"
  # error: every board with its key and columns in order, then the columns no
  # board holds (docs/design/multi-boards.md, instructions block).
  module Instructions
    module_function

    def block(project)
      [ "### Boards", *columns(project),
        "Column names are unique in this project. Name a column when you create a task." ].join("\n")
    end

    def columns(project)
      lines = project.boards.map do |board|
        names = board.ordered_columns.map(&:name)
        "- #{board.label}: #{names.any? ? names.join(', ') : 'no columns'}"
      end
      unplaced = project.board_columns.where.missing(:board_column_placements).order(:id).pluck(:name)
      lines << "- Not on any board: #{unplaced.join(', ')}" if unplaced.any?
      lines
    end
  end
end
