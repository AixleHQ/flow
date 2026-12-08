# frozen_string_literal: true

module Gates
  # The columns an agent names in `on_pass` / `on_fail` when it creates a gate,
  # looked up on the task's board.
  module Route
    class UnknownColumn < StandardError; end

    PARAMS = {
      on_pass: "Board column to move the task to when the gate passes. Leave it out to run this column's " \
               "workflow again.",
      on_fail: "Board column to move the task to when the gate fails (or goes stale). Leave it out to run this " \
               "column's workflow again."
    }.freeze

    module_function

    def columns(board, on_pass:, on_fail:)
      { on_pass_column: find(board, on_pass, "on_pass"), on_fail_column: find(board, on_fail, "on_fail") }
    end

    def find(board, name, param)
      return nil if name.blank?

      columns = board.board_columns.order(:position)
      columns.find_by(name: name.to_s.strip) ||
        raise(UnknownColumn, "#{param}: no column '#{name}' on this board. Columns: #{columns.map(&:name).join(', ')}")
    end
  end
end
