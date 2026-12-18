# frozen_string_literal: true

module Boards
  # The only code that turns a caller's `board` argument into a board
  # (docs/design/multi-boards.md, board addressing). Keys compare after
  # upcasing. Only a call that changes one board's layout needs a board
  # (#require!); every other call works on the whole project when it names
  # none (#find returns nil).
  class Resolver
    attr_reader :project

    def initialize(project, tool: nil, caller_id: nil)
      @project = project
      @tool = tool
      @caller_id = caller_id
    end

    def boards
      @boards ||= project.boards.to_a
    end

    # The board `key` names, nil when no key is given.
    def find(key)
      return nil if key.blank?

      wanted = key.to_s.strip.upcase
      boards.find { |board| board.key == wanted } || refuse(UnknownBoard.new(wanted, boards))
    end

    # The board `key` names; with no key, the project's only board.
    def require!(key)
      return find(key) if key.present?
      return boards.first if boards.one?
      return refuse(NoBoard.new) if boards.empty?

      refuse(BoardRequired.new(boards))
    end

    # Refuses a column the given board does not hold. With no board, any
    # column of the project passes.
    def check_column!(board, column)
      return column if board.nil? || column.nil?
      return column if board.board_column_placements.exists?(board_column_id: column.id)

      refuse(ColumnOffBoard.new(column, board))
    end

    # A column of the project by id (another project's id finds nothing).
    def column_by_id(id)
      return nil if id.blank?

      TenantScope.owned(BoardColumn, project: project).find_by(id: id)
    end

    # A column of the project by name, compared as column names are unique.
    def column_by_name(name)
      return nil if name.blank?

      project.board_columns.named(name).first
    end

    private

    def refuse(error)
      Telemetry.refused(error, project: project, tool: @tool, caller_id: @caller_id)
      raise error
    end
  end
end
