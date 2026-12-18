# frozen_string_literal: true

module Boards
  # The Boards block of an agent's instructions and of the "column required"
  # error: every board with its key and columns in order, then the columns no
  # board holds (docs/design/multi-boards.md, instructions block).
  module Instructions
    module_function

    def block(project)
      lines = [ "### Boards" ]
      project.boards.each do |board|
        names = board.ordered_columns.map(&:name)
        lines << "- #{board.label}: #{names.any? ? names.join(', ') : 'no columns'}"
      end
      unplaced = project.board_columns.where.missing(:board_column_placements).order(:id).pluck(:name)
      lines << "- Not on any board: #{unplaced.join(', ')}" if unplaced.any?
      lines << "Column names are unique in this project. Name a column when you create a task."
      lines.join("\n")
    end
  end
end
