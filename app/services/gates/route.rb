# frozen_string_literal: true

module Gates
  # The columns an agent names in `on_pass` / `on_fail` when it creates a gate,
  # looked up among the columns of the task's project.
  module Route
    class UnknownColumn < StandardError; end

    PARAMS = {
      on_pass: "Board column to move the task to when the gate passes. Leave it out to run this column's " \
               "workflow again.",
      on_fail: "Board column to move the task to when the gate fails (or goes stale). Leave it out to run this " \
               "column's workflow again."
    }.freeze

    module_function

    def columns(project, on_pass:, on_fail:)
      { on_pass_column: find(project, on_pass, "on_pass"), on_fail_column: find(project, on_fail, "on_fail") }
    end

    def find(project, name, param)
      return nil if name.blank?

      columns = project.board_columns.in_project_order
      columns.find_by(name: name.to_s.strip) ||
        raise(UnknownColumn, "#{param}: no column '#{name}' in this project. Columns: #{columns.map(&:name).join(', ')}")
    end
  end
end
