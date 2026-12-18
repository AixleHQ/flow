# frozen_string_literal: true

# An ordered selection of the project's columns (docs/design/multi-boards.md).
# A board owns no task and no column: deleting one removes the grouping only.
class Board < ApplicationRecord
  KEY_FORMAT = /\A[A-Z0-9]{2,5}\z/
  RESERVED_KEYS = %w[MAP].freeze
  FIRST_BOARD_NAME = "Default"
  FIRST_BOARD_KEY = "DEF"

  belongs_to :project
  has_many :board_column_placements, -> { order(:position) }, dependent: :delete_all, inverse_of: :board
  has_many :board_columns, -> { order("board_column_placements.position") }, through: :board_column_placements
  has_many :board_tasks, through: :board_columns
  has_many :board_visits, dependent: :delete_all

  normalizes :name, with: ->(name) { name.strip }
  normalizes :key, with: ->(key) { key.strip.upcase }

  validates :name, presence: true, uniqueness: { scope: :project_id, case_sensitive: false }
  validates :key, presence: true, format: { with: KEY_FORMAT }, exclusion: { in: RESERVED_KEYS },
                  uniqueness: { scope: :project_id }

  scope :in_order, -> { order(:created_at, :id) }

  before_validation :derive_key, on: :create

  after_commit :broadcast_updates, on: :update

  def self.create_from_preset(project:, preset_key:)
    preset = BoardPresets.find(preset_key)
    raise ActiveRecord::RecordNotFound, "Invalid preset: #{preset_key}" unless preset

    transaction do
      board = create_from_columns(project: project, columns: preset[:columns])
      board.update_column(:preset_origin, preset_key.to_s)
      board
    end
  end

  # A project's first board, "Default" with the key DEF, made of new columns.
  # @param columns [Array<Hash>] `{ name:, purpose: }` in board order.
  def self.create_from_columns(project:, columns:, name: FIRST_BOARD_NAME, key: FIRST_BOARD_KEY)
    transaction do
      board = create!(project: project, name: name, key: key)
      columns.each_with_index do |col_def, index|
        col_def = col_def.to_h.symbolize_keys
        column = project.board_columns.create!(name: col_def[:name], purpose: col_def[:purpose])
        board.board_column_placements.create!(board_column: column, project: project, position: index + 1)
      end
      board
    end
  end

  # The board's columns in its order, each carrying its place as `board_position`.
  def ordered_columns
    board_columns.select("board_columns.*", "board_column_placements.position AS board_position")
  end

  # A board made from a preset stops being that preset once its columns change.
  # SQL, not update_column: a board's lock_version moves only with its settings.
  def self.detach_presets(ids)
    where(id: ids).where.not(preset_origin: nil).update_all([ "preset_origin = ?", nil ])
  end

  def label = "#{name} (#{key})"

  def holds?(column) = board_column_placements.exists?(board_column_id: column.id)

  # Puts a column of the project at the end of the board, or at `position`.
  def place!(column, position: nil)
    placement = board_column_placements.find_or_initialize_by(board_column: column)
    return placement if placement.persisted?

    placement.update!(project: project)
    if position
      ids = ordered_column_ids - [ column.id ]
      reorder_columns!(ids.insert((position - 1).clamp(0, ids.size), column.id))
    end
    placement
  end

  def remove!(column)
    board_column_placements.where(board_column_id: column.id).delete_all
    Positions.compact!(board_column_placements)
    Board.detach_presets(id)
    BoardRefresh.request_board(self)
  end

  # The board's columns in the order of `column_ids`; columns left out keep
  # their order after the named ones.
  def reorder_columns!(column_ids)
    by_column = board_column_placements.pluck(:board_column_id, :id).to_h
    Positions.reorder!(board_column_placements, Array(column_ids).filter_map { |id| by_column[id.to_i] })
    Board.detach_presets(id)
    BoardRefresh.request_board(self)
  end

  def ordered_column_ids = board_column_placements.reorder(:position, :id).pluck(:board_column_id)

  def self.ransackable_attributes(_auth_object = nil)
    %w[name key preset_origin created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[project board_columns]
  end

  private

  def derive_key
    self.key = Boards::Key.derive(name, taken: project&.boards&.pluck(:key).to_a) if key.blank?
  end

  def broadcast_updates
    broadcast_refresh_to(self)
  end
end
