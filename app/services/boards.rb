# frozen_string_literal: true

# The board errors every surface returns unchanged: personal MCP tools,
# in-session tools, REST (422, or 409 for BoardConflict) and the web pages.
# Their texts are a contract with agents (docs/design/multi-boards.md, errors).
module Boards
  class Error < StandardError
    class_attribute :code, instance_writer: false

    private

    def board_list(boards) = boards.map(&:label).join(", ")
  end

  class NoBoard < Error
    self.code = "no_board"

    def initialize = super("This project has no board — create one with setup_board.")
  end

  class BoardRequired < Error
    self.code = "board_required"

    def initialize(boards)
      super(%(board required: this project has #{board_list(boards)}. Pass board: "<KEY>".))
    end
  end

  class UnknownBoard < Error
    self.code = "unknown_board"

    def initialize(key, boards)
      super("no board #{key.to_s.strip.upcase}: this project has #{board_list(boards)}.")
    end
  end

  class ColumnOffBoard < Error
    self.code = "column_off_board"

    def initialize(column, board)
      boards = column.boards.to_a
      place = boards.empty? ? "it is on no board" : "it is on #{board_list(boards)}"
      super(%(column "#{column.name}" is not on board #{board.key}; #{place}.))
    end
  end

  class ColumnRequired < Error
    self.code = "column_required"

    def initialize(project)
      super("column required: name one of these columns.\n#{Instructions.block(project)}")
    end
  end

  class BoardColumnRequired < Error
    self.code = "column_required"

    def initialize(board)
      super("column required on board #{board.key}: #{board.ordered_columns.map(&:name).join(', ')}.")
    end
  end

  class LastBoard < Error
    self.code = "last_board"

    def initialize = super("Cannot delete the last board of this project.")
  end

  class KeyTaken < Error
    self.code = "invalid_key"

    def initialize(key, board) = super("#{key} is already used by #{board.name}.")
  end

  class KeyMalformed < Error
    self.code = "invalid_key"

    def initialize = super("Use 2–5 letters or digits.")
  end

  class KeyReserved < Error
    self.code = "invalid_key"

    def initialize(key) = super("#{key} is reserved.")
  end

  class BoardNameTaken < Error
    self.code = "name_taken"

    def initialize(board) = super("#{board.name} already exists. Pick another name.")
  end

  class ColumnNameTaken < Error
    self.code = "name_taken"

    def initialize(column)
      boards = column.boards.to_a
      if boards.empty?
        super("#{column.name} already exists (not on any board). Pick another name.")
      else
        super("#{column.name} already exists on #{boards.map(&:name).join(', ')}. Pick another name.")
      end
    end
  end

  class ColumnHasTasks < Error
    self.code = "column_has_tasks"

    def initialize(column, count, archived_only)
      tasks = archived_only ? "#{count} archived #{'task'.pluralize(count)}" : "#{count} #{'task'.pluralize(count)}"
      move = count == 1 ? "Move it to another column, then delete the column." : "Move them to another column, then delete it."
      super("#{column.name} has #{tasks}. #{move}")
    end
  end

  class NameRequired < Error
    self.code = "name_required"

    def initialize = super("Name is required.")
  end

  class NoColumns < Error
    self.code = "no_columns"

    def initialize = super("Add at least one column.")
  end

  class BoardConflict < Error
    self.code = "board_conflict"

    def initialize(board) = super("#{board.name} changed since you loaded it. Reload and try again.")
  end
end
