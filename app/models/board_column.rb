# frozen_string_literal: true

# A column of the project. Boards hold it through placements: on several boards
# it is shared, on none it still holds its tasks.
class BoardColumn < ApplicationRecord
  PROJECT_ORDER = "first_place.board_created_at ASC NULLS LAST, first_place.first_board_id ASC NULLS LAST, " \
                  "first_place.first_position ASC NULLS LAST, board_columns.id ASC"
  TASKS_COUNT = "(SELECT COUNT(*) FROM board_tasks WHERE board_tasks.board_column_id = board_columns.id " \
                "AND board_tasks.archived_at IS NULL) AS tasks_count"

  belongs_to :project
  has_many :board_column_placements, dependent: :delete_all, inverse_of: :board_column
  has_many :boards, -> { in_order }, through: :board_column_placements
  has_one :column_workflow_binding, dependent: :destroy
  has_many :board_tasks, dependent: :restrict_with_error
  has_many :from_column_transitions, class_name: "ColumnTransition", foreign_key: :from_column_id,
                                     dependent: nil, inverse_of: :from_column
  has_many :to_column_transitions, class_name: "ColumnTransition", foreign_key: :to_column_id,
                                   dependent: nil, inverse_of: :to_column

  normalizes :name, with: ->(name) { name.strip }

  validates :name, presence: true
  validate :name_unique_in_project, if: -> { name.present? && (new_record? || will_save_change_to_name?) }

  # Total active tasks per column, as a `tasks_count` attribute on each row. The board
  # header shows the real total while the column itself holds only the pages it has
  # loaded, so the count cannot come from the task payload.
  scope :with_tasks_count, -> { select_values.empty? ? select("board_columns.*", TASKS_COUNT) : select(TASKS_COUNT) }

  # The project's columns in one line (docs/design/multi-boards.md, column order):
  # boards in creation order, each board's columns in its order, each column once,
  # then the columns no board holds.
  scope :in_project_order, -> {
    joins(<<~SQL.squish).order(Arel.sql(PROJECT_ORDER))
      LEFT JOIN LATERAL (
        SELECT boards.created_at AS board_created_at, boards.id AS first_board_id, p.position AS first_position
        FROM board_column_placements p JOIN boards ON boards.id = p.board_id
        WHERE p.board_column_id = board_columns.id
        ORDER BY boards.created_at, boards.id, p.position
        LIMIT 1
      ) first_place ON TRUE
    SQL
  }
  scope :named, ->(name) { where("lower(btrim(board_columns.name)) = lower(btrim(?))", name.to_s) }

  # In a one-board project a list with no board resolves to that board, so each
  # column carries its place on it; needs in_project_order's join.
  scope :with_first_position, -> {
    columns = select_values.empty? ? [ "board_columns.*" ] : []
    select(*columns, "first_place.first_position AS board_position")
  }

  before_destroy :remember_boards, prepend: true
  after_save :detach_presets
  after_destroy :detach_presets
  after_commit :refresh_boards

  # A column's place on a board, when it was read through Board#ordered_columns.
  def board_position
    attributes["board_position"]
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[name purpose created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[project boards]
  end

  private

  def remember_boards
    @board_ids_before_destroy = board_column_placements.pluck(:board_id)
  end

  def detach_presets
    Board.detach_presets(@board_ids_before_destroy || board_column_placements.pluck(:board_id))
  end

  def refresh_boards
    if destroyed?
      BoardRefresh.request_board(@board_ids_before_destroy)
      BoardRefresh.request_project(project)
    else
      BoardRefresh.request_columns(self)
    end
  end

  def name_unique_in_project
    other = project&.board_columns&.named(name)&.where&.not(id: id)&.first
    return unless other

    errors.add(:base, Boards::ColumnNameTaken.new(other).message)
  end
end
