# frozen_string_literal: true

class BoardTask < ApplicationRecord
  include AnalyticsTracked

  after_create_commit { report_analytics("board_task_created", bulk_count: 1) }
  after_update_commit do
    if saved_change_to_archived_at? && archived_at.present?
      report_analytics("board_task_archived", bulk_count: 1)
    elsif saved_change_to_board_column_id?
      report_analytics("board_task_moved", bulk_count: 1)
    end
  end

  extend Enumerize
  include DecodesHtmlEntities

  belongs_to :project
  belongs_to :board_column
  belongs_to :assignee, class_name: "User", optional: true
  belongs_to :assignee_team, class_name: "ProjectTeam", optional: true, inverse_of: :assigned_tasks
  belongs_to :created_by, class_name: "User", optional: true
  belongs_to :parent_task, class_name: "BoardTask", optional: true
  has_many :child_tasks, class_name: "BoardTask", foreign_key: :parent_task_id, dependent: :nullify
  has_many :task_comments, dependent: :destroy
  has_many :task_assets, dependent: :destroy
  has_many :workflow_runs, dependent: :nullify
  has_many :column_transitions, dependent: :delete_all
  has_many :board_activities, dependent: :delete_all
  has_many :gates, dependent: :destroy
  has_many :external_resources, dependent: :delete_all
  has_many :pending_gates, -> { pending }, class_name: "Gate", dependent: :destroy
  has_many :task_budgets, dependent: :destroy

  enumerize :task_type, in: %i[epic story bug not_specified], default: :not_specified, predicates: true
  enumerize :priority, in: %i[low medium high critical]

  decodes_html_entities :title

  validates :title, presence: true
  validate :column_in_project

  validate :parent_must_be_epic, if: -> { parent_task_id.present? }
  validate :parent_same_project, if: -> { parent_task_id.present? }
  validate :max_one_level_nesting, if: -> { parent_task_id.present? }
  validate :assignee_is_project_member, if: -> { assignee_id.present? }
  validate :assignee_team_in_project, if: -> { assignee_team_id.present? }
  validate :one_assignee
  validate :field_values_fit_board_fields, if: -> { @fields_not_an_object || will_save_change_to_field_values? }

  before_validation :inherit_project, on: :create
  before_validation :assign_next_position, on: :create
  before_validation :keep_one_assignee
  before_create :assign_number
  after_destroy { Notifications.forget(self) }
  after_commit :touch_board
  after_commit :broadcast_task_updates
  after_update_commit :reorder_waiting_sessions, if: :moves_waiting_sessions?

  # How many tasks one board column loads at a time — the size of the first page
  # the board page ships in its props, and of every page the column then pulls in
  # as it is scrolled.
  PAGE_SIZE = 25

  scope :for_company, ->(company) { joins(:project).where(projects: { company_id: company.id }) }
  scope :with_tag, ->(tag) { where("? = ANY(tags)", tag) }
  scope :tags_overlap, ->(tags) { where("tags && ARRAY[?]::varchar[]", Array(tags)) }
  scope :tags_contains, ->(tags) { where("tags @> ARRAY[?]::varchar[]", Array(tags)) }
  # What a person types to find a task: words from its title, or its number
  # with or without the `#` — the same match the board's search box makes.
  scope :matching, ->(query) {
    text = query.to_s.strip
    by_title = where("board_tasks.title ILIKE ?", "%#{sanitize_sql_like(text)}%")
    number = text.delete_prefix("#")
    number.match?(/\A\d+\z/) ? by_title.or(where(number: number.to_i)) : by_title
  }
  scope :active, -> { where(archived_at: nil) }
  scope :archived, -> { where.not(archived_at: nil) }
  # Board ordering. `position` is only unique-ish within a column, so the id keeps
  # offset pagination from re-serving or skipping a row between pages.
  scope :in_board_order, -> { order(:position, :id) }
  # The counts a card shows, read in the same query instead of loading every comment,
  # child task and asset behind them (BoardTaskResource reads these columns when present).
  scope :with_card_counts, -> {
    select(Arel.sql(<<~SQL))
      board_tasks.*,
      (SELECT COUNT(*) FROM task_comments WHERE board_task_id = board_tasks.id) AS comments_count,
      (SELECT COUNT(*) FROM board_tasks children WHERE children.parent_task_id = board_tasks.id) AS children_count,
      (SELECT COUNT(*) FROM task_assets WHERE board_task_id = board_tasks.id) AS assets_count
    SQL
  }

  # Reading order for a flat listing that spans columns: columns left to right,
  # tasks top to bottom inside each one. `in_board_order` cannot do this job by
  # itself — `position` restarts per column, so rows of different columns would
  # interleave in whatever order the planner felt like, and offset pagination
  # over an unstable order re-serves some tasks while never showing others.
  # With a board, its columns in its order; without one, the project's column
  # order (BoardColumn.in_project_order).
  scope :in_flat_order, ->(board = nil) {
    if board
      joins(board_column: :board_column_placements)
        .where(board_column_placements: { board_id: board.id })
        .order("board_column_placements.position ASC, board_tasks.position ASC, board_tasks.id ASC")
    else
      joins(:board_column).merge(BoardColumn.in_project_order).order("board_tasks.position ASC, board_tasks.id ASC")
    end
  }

  # The first `limit` tasks of *every* column, in one query — what keeps the board's
  # initial payload bounded on a board with hundreds of tasks per column. Ranking
  # happens in a window function because SQL has no per-group LIMIT.
  scope :first_per_column, ->(limit) {
    ranked = all.reorder(nil).select(
      "board_tasks.id, ROW_NUMBER() OVER (" \
      "PARTITION BY board_tasks.board_column_id ORDER BY board_tasks.position ASC, board_tasks.id ASC" \
      ") AS column_rank"
    )

    where(id: BoardTask.from(ranked, :ranked).where("ranked.column_rank <= ?", limit).select("ranked.id"))
  }

  def archived?
    archived_at.present?
  end

  # Merges `changes` (field key => value) into the task's field values: a key left out keeps
  # its value, and nil or "" clears it. Values are cast to what their field stores; one that
  # does not fit stays as given so validation reports it.
  def assign_fields(changes)
    @fields_not_an_object = !changes.respond_to?(:each_pair)
    return if @fields_not_an_object

    fields = project.board_fields.index_by(&:key)
    merged = field_values.dup
    changes.each_pair do |key, value|
      key = key.to_s
      cast = cast_or_keep(fields[key], value)
      cast.nil? ? merged.delete(key) : merged[key] = cast
    end
    self.field_values = merged
  end

  def self.ransackable_attributes(_auth_object = nil)
    %w[id number title task_type priority assignee_id assignee_team_id board_column_id parent_task_id position created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[project board_column assignee assignee_team parent_task child_tasks]
  end

  # The boards that show the task: the boards that hold its column.
  def boards
    board_column.boards
  end

  private

  # Under furthest along or task priority first, the task's place decides
  # where its waiting sessions stand in the project's queue.
  def moves_waiting_sessions?
    saved_change_to_board_column_id? || saved_change_to_position? || saved_change_to_priority?
  end

  def reorder_waiting_sessions
    return unless Deployment.saas?

    SessionAdmissionKey.recompute!(project) if project.queue_order.in?(%w[furthest_along task_priority])
  end

  def analytics_project = project

  def touch_board
    BoardRefresh.request_columns(board_column_id, saved_change_to_board_column_id&.first)
  end

  def broadcast_task_updates
    broadcast_refresh_to(self)
  end

  def field_values_fit_board_fields
    if @fields_not_an_object || !field_values.is_a?(Hash)
      errors.add(:base, "Fields must be an object of field key => value")
      return
    end

    fields = project.board_fields.index_by(&:key)
    field_values.each do |key, value|
      field = fields[key]
      if field.nil?
        errors.add(:base, "Unknown field: #{key.to_s.truncate(40)}")
      elsif !field.valid_value?(value)
        errors.add(:base, field_error(field, value))
      end
    end
  end

  def cast_or_keep(field, value)
    field ? field.cast(value) : value
  rescue BoardField::InvalidValue
    value
  end

  def field_error(field, value)
    field.cast(value)
    "#{field.display_name} cannot hold #{value.inspect.truncate(60)}"
  rescue BoardField::InvalidValue => e
    e.message
  end

  def inherit_project
    self.project ||= board_column&.project
  end

  def assign_next_position
    return if position.present?

    self.position = board_column&.board_tasks&.maximum(:position).to_i + 1
  end

  def assign_number
    self.number = project.next_task_number!
  end

  def column_in_project
    return unless board_column && project
    return if board_column.project_id == project_id

    errors.add(:board_column, "must belong to the same project")
  end

  def parent_must_be_epic
    errors.add(:parent_task, "must be an epic") unless parent_task&.task_type&.to_sym == :epic
  end

  def parent_same_project
    errors.add(:parent_task, "must belong to the same project") unless parent_task&.project_id == project_id
  end

  def max_one_level_nesting
    errors.add(:parent_task, "cannot nest more than one level deep") if parent_task&.parent_task_id.present?
  end

  def assignee_is_project_member
    return if assignee && project&.accessible_by?(assignee)

    errors.add(:assignee, "must be a member of the project")
  end

  def assignee_team_in_project
    return if assignee_team && assignee_team.project_id == project_id

    errors.add(:assignee_team, "must be a team of this project")
  end

  # Assigning a person unassigns the team, and the other way round; naming both at
  # once is left for #one_assignee to refuse.
  def keep_one_assignee
    person = will_save_change_to_assignee_id? && assignee_id.present?
    team = will_save_change_to_assignee_team_id? && assignee_team_id.present?
    if person && !team
      self.assignee_team_id = nil
    elsif team && !person
      self.assignee_id = nil
    end
  end

  def one_assignee
    errors.add(:base, "A task is assigned to a person or a team, not both") if assignee_id.present? && assignee_team_id.present?
  end
end
