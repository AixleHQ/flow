# frozen_string_literal: true

require "test_helper"
%w[
  20261218111755_add_last_task_number_to_projects
  20261218111758_rename_duplicate_board_column_names
  20261218111802_place_board_columns_on_boards
  20261218111805_add_key_to_boards
  20261218111808_add_project_to_board_records
  20261218111812_keep_transitions_of_deleted_columns
  20261218111815_create_board_visits
  20261218111818_move_board_records_to_projects
].each { |file| require Rails.root.join("db/migrate/#{file}") }

# The release's migrations as one unit: down to the one-board schema, up to the
# project-level one, and down again, as an operator's rollback runs them.
class MultiBoardMigrationsTest < ActiveSupport::TestCase
  MIGRATIONS = [
    AddLastTaskNumberToProjects, RenameDuplicateBoardColumnNames, PlaceBoardColumnsOnBoards, AddKeyToBoards,
    AddProjectToBoardRecords, KeepTransitionsOfDeletedColumns, CreateBoardVisits, MoveBoardRecordsToProjects
  ].freeze
  MODELS = [
    Project, Board, BoardColumn, BoardColumnPlacement, BoardTask, BoardField, BoardViewPreset, BoardActivity,
    ColumnTransition, BoardVisit
  ].freeze

  setup do
    @company = create(:company)
    @owner = create(:user, company: @company)
  end

  teardown { MODELS.each(&:reset_column_information) }

  test "up gives each board's columns to its project, renames duplicate names and keeps every task's number and column" do
    project = create(:project, company: @company, owner: @owner)
    bare = create(:project, company: @company, owner: @owner)
    migrate_all(:down)

    board = insert(:boards, project_id: project.id, name: "Dev Team", last_task_number: 5)
    columns = [ "Backlog", "backlog ", "Backlog 2", "Done" ].each_with_index.map do |name, index|
      insert(:board_columns, board_id: board, name: name, position: index + 1)
    end
    first = insert(:board_tasks, board_id: board, board_column_id: columns[0], number: 3, title: "One", position: 1)
    second = insert(:board_tasks, board_id: board, board_column_id: columns[1], number: 7, title: "Two", position: 1)
    insert(:board_fields, board_id: board, key: "size", label: "Size", field_type: "text", position: 1)

    migrate_all(:up)

    assert_equal [ [ "Default", "DEF" ] ], rows("SELECT name, key FROM boards WHERE project_id = #{project.id}")
    assert_equal [ "Backlog", "backlog 3", "Backlog 2", "Done" ], board_column_names(board)
    assert_equal columns, values("SELECT id FROM board_columns WHERE project_id = #{project.id} ORDER BY id")
    assert_equal 7, value("SELECT last_task_number FROM projects WHERE id = #{project.id}")
    assert_equal 0, value("SELECT last_task_number FROM projects WHERE id = #{bare.id}")
    assert_equal [ [ first, project.id, 3, columns[0] ], [ second, project.id, 7, columns[1] ] ],
                 rows("SELECT id, project_id, number, board_column_id FROM board_tasks WHERE id IN (#{first}, #{second}) ORDER BY id")
    assert_equal [ project.id ], values("SELECT project_id FROM board_fields WHERE key = 'size'")
    assert_equal 0, value("SELECT count(*) FROM boards WHERE project_id = #{bare.id}")
  end

  test "down glues a project's boards into its first one, shared columns once, columns on no board last" do
    project = create(:project, company: @company, owner: @owner)
    dev = create(:board, project: project, name: "Dev", key: "DEV", created_at: 3.days.ago)
    qa = create(:board, project: project, name: "QA", key: "QA", created_at: 2.days.ago)
    ops = create(:board, project: project, name: "Ops", key: "OPS", created_at: 1.day.ago)
    ready = create(:board_column, board: dev, name: "Ready")
    doing = create(:board_column, board: dev, name: "In progress")
    qa.place!(doing)
    testing = create(:board_column, board: qa, name: "Testing")
    deploy = create(:board_column, board: ops, name: "Deploy")
    icebox = create(:board_column, project: project, name: "Icebox")
    tested = create(:board_task, board_column: testing)
    frozen = create(:board_task, board_column: icebox)
    preset = BoardViewPreset.create!(project: project, user: @owner, name: "Bugs",
                                     filters: { "task_type" => "bug", "board_ids" => [ qa.id ], "column_ids" => [ testing.id ] })
    BoardActivity.create!(project: project, event_type: :board_created, actor: @owner, actor_type: :human)

    migrate_all(:down)

    assert_equal [ dev.id ], values("SELECT id FROM boards WHERE project_id = #{project.id}")
    assert_equal [ ready.id, doing.id, testing.id, deploy.id, icebox.id ],
                 values("SELECT id FROM board_columns WHERE board_id = #{dev.id} ORDER BY position")
    assert_equal [ 1, 2, 3, 4, 5 ], values("SELECT position FROM board_columns WHERE board_id = #{dev.id} ORDER BY position")
    assert_equal [ [ tested.id, dev.id, tested.number, testing.id ], [ frozen.id, dev.id, frozen.number, icebox.id ] ],
                 rows("SELECT id, board_id, number, board_column_id FROM board_tasks WHERE board_id = #{dev.id} ORDER BY id")
    assert_equal 2, value("SELECT last_task_number FROM boards WHERE id = #{dev.id}")
    assert_equal({ "task_type" => "bug" }, JSON.parse(value("SELECT filters FROM board_view_presets WHERE id = #{preset.id}")))
    assert_equal 0, value("SELECT count(*) FROM board_activities WHERE event_type = 'board_created'")
  end

  test "down gives a project with columns but no board a board, and up again restores the one-board project" do
    project = create(:project, company: @company, owner: @owner)
    column = create(:board_column, project: project, name: "Inbox")
    task = create(:board_task, board_column: column)

    migrate_all(:down)

    board = value("SELECT id FROM boards WHERE project_id = #{project.id}")
    assert_equal [ [ column.id, board, 1 ] ], rows("SELECT id, board_id, position FROM board_columns WHERE id = #{column.id}")
    assert_equal [ [ board, task.number ] ], rows("SELECT board_id, number FROM board_tasks WHERE id = #{task.id}")

    migrate_all(:up)

    assert_equal [ [ board, "Default", "DEF" ] ], rows("SELECT id, name, key FROM boards WHERE project_id = #{project.id}")
    assert_equal [ "Inbox" ], board_column_names(board)
    assert_equal [ [ project.id, task.number, column.id ] ],
                 rows("SELECT project_id, number, board_column_id FROM board_tasks WHERE id = #{task.id}")
    assert_equal task.number, value("SELECT last_task_number FROM projects WHERE id = #{project.id}")
  end

  test "a deleted column keeps its transitions; down drops those that lead into it" do
    project = create(:project, company: @company, owner: @owner)
    board = create(:board, project: project)
    from = create(:board_column, board: board, name: "From")
    to = create(:board_column, board: board, name: "To")
    task = create(:board_task, board_column: from)
    TaskService.move(task: task, to_column: to, actor: @owner)
    TaskService.move(task: task, to_column: from, actor: @owner)
    to.reload.destroy!

    assert_equal 2, ColumnTransition.where(board_task: task).count

    migrate_all(:down)

    assert_equal [ [ nil, from.id ] ], rows("SELECT from_column_id, to_column_id FROM column_transitions WHERE board_task_id = #{task.id}")
  end

  private

  def migrate_all(direction)
    ordered = direction == :up ? MIGRATIONS : MIGRATIONS.reverse
    ordered.each do |klass|
      migration = klass.new
      migration.suppress_messages { migration.migrate(direction) }
    end
    MODELS.each(&:reset_column_information)
  end

  def insert(table, attrs)
    now = Time.current
    attrs = attrs.merge(created_at: now, updated_at: now)
    conn = ActiveRecord::Base.connection
    conn.select_value(<<~SQL.squish)
      INSERT INTO #{table} (#{attrs.keys.join(', ')}) VALUES (#{attrs.values.map { |v| conn.quote(v) }.join(', ')}) RETURNING id
    SQL
  end

  def board_column_names(board_id)
    values(<<~SQL.squish)
      SELECT board_columns.name FROM board_column_placements
      JOIN board_columns ON board_columns.id = board_column_placements.board_column_id
      WHERE board_column_placements.board_id = #{board_id} ORDER BY board_column_placements.position
    SQL
  end

  def value(sql) = ActiveRecord::Base.connection.select_value(sql)
  def values(sql) = ActiveRecord::Base.connection.select_values(sql)
  def rows(sql) = ActiveRecord::Base.connection.select_rows(sql)
end
