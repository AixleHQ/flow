# frozen_string_literal: true

module Boards
  # Creating and deleting project columns. A column is created on a board; it is
  # deleted from the project, so from every board that holds it, and only while
  # it holds no task (an archived one included).
  module Columns
    module_function

    def create!(board:, name:, purpose: nil, position: nil)
      project = board.project
      BoardColumn.transaction do
        column = project.board_columns.create!(name: name, purpose: purpose)
        board.place!(column, position: position)
        column
      end
    rescue ActiveRecord::RecordInvalid => e
      raise taken_error(project, name) || e
    rescue ActiveRecord::RecordNotUnique
      raise taken_error(project, name)
    end

    def rename!(column, name)
      column.update!(name: name)
      column
    rescue ActiveRecord::RecordInvalid => e
      raise taken_error(column.project, name, except: column) || e
    rescue ActiveRecord::RecordNotUnique
      raise taken_error(column.project, name, except: column)
    end

    def destroy!(column)
      held = column.board_tasks.count
      raise ColumnHasTasks.new(column, held, column.board_tasks.active.none?) if held.positive?

      boards = column.boards.to_a
      column.destroy!
      boards.each { |board| Positions.compact!(board.board_column_placements) }
      column
    end

    def taken_error(project, name, except: nil)
      other = project.board_columns.named(name).where.not(id: except&.id).first
      ColumnNameTaken.new(other) if other
    end
  end
end
