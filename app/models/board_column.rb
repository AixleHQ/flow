# frozen_string_literal: true

class BoardColumn < ApplicationRecord
  belongs_to :board
  has_one :column_workflow_binding, dependent: :destroy
  has_many :board_tasks, dependent: :restrict_with_error
  has_many :from_column_transitions, class_name: "ColumnTransition", foreign_key: :from_column_id, dependent: :delete_all, inverse_of: :from_column
  has_many :to_column_transitions, class_name: "ColumnTransition", foreign_key: :to_column_id, dependent: :delete_all, inverse_of: :to_column

  validates :name, presence: true
  validates :position, presence: true, uniqueness: { scope: :board_id }

  # Total active tasks per column, as a `tasks_count` attribute on each row. The board
  # header shows the real total while the column itself holds only the pages it has
  # loaded, so the count cannot come from the task payload — and a count per column
  # would be an N+1, hence the single GROUP BY.
  scope :with_tasks_count, -> {
    select("board_columns.*, COUNT(board_tasks.id) AS tasks_count")
      .joins(
        "LEFT OUTER JOIN board_tasks ON board_tasks.board_column_id = board_columns.id " \
        "AND board_tasks.archived_at IS NULL"
      )
      .group("board_columns.id")
  }

  before_validation :assign_next_position, on: :create
  after_save :detach_preset
  after_destroy :detach_preset
  after_commit :touch_board

  # The default budget of the workflow bound to this column, or nil. A column has no
  # budget of its own (docs/design/task-budgets.md §3.2).
  def budget_default
    workflow_id = column_workflow_binding&.workflow_id
    return unless workflow_id
    return @budget_default if defined?(@budget_default)

    board.project.task_budget_defaults.find_by(workflow_id: workflow_id)
  end

  # Hands a list of columns (their bindings already loaded) their budget default and
  # sharing flag in one query however many there are, so rendering them stays flat.
  # Returns the columns.
  def self.preload_budgets(columns)
    columns = columns.to_a
    bound = columns.select { |column| column.column_workflow_binding }
    return columns if bound.empty?

    defaults = TaskBudgetDefault.joins("INNER JOIN boards ON boards.project_id = task_budget_defaults.project_id")
                                .where(boards: { id: bound.map(&:board_id).uniq }).where.not(workflow_id: nil)
                                .select("task_budget_defaults.*", "boards.id AS owning_board_id")
                                .index_by { |row| [ row[:owning_board_id], row.workflow_id ] }
    columns_by_workflow = bound.group_by { |column| [ column.board_id, column.column_workflow_binding.workflow_id ] }
    bound.each do |column|
      workflow_id = column.column_workflow_binding.workflow_id
      column.instance_variable_set(:@budget_default, defaults[[ column.board_id, workflow_id ]])
      column.instance_variable_set(:@budget_shared, columns_by_workflow[[ column.board_id, workflow_id ]].size > 1)
    end
    columns
  end

  # Another column of the board is bound to the same workflow, so they share one budget.
  def budget_shared?
    workflow_id = column_workflow_binding&.workflow_id
    return false unless workflow_id
    return @budget_shared if defined?(@budget_shared)

    board.board_columns.joins(:column_workflow_binding)
         .where(column_workflow_bindings: { workflow_id: workflow_id }).where.not(id: id).exists?
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[name position purpose created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[board]
  end

  private

  def touch_board
    BoardRefresh.request(board)
  end

  def assign_next_position
    return if position.present?

    self.position = (board&.board_columns&.maximum(:position).to_i) + 1
  end

  def detach_preset
    board.update_column(:preset_origin, nil) if board&.persisted? && board.preset_origin.present?
  end
end
