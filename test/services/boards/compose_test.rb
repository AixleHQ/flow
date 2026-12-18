# frozen_string_literal: true

require "test_helper"

class Boards::ComposeTest < ActiveSupport::TestCase
  setup do
    @user = create(:user)
    @project = create(:project, :standalone)
    @dev = create(:board, project: @project, name: "Dev", key: "DEV")
    @backlog = create(:board_column, board: @dev, name: "Backlog")
    @doing = create(:board_column, board: @dev, name: "Doing")
    @done = create(:board_column, board: @dev, name: "Done")
    @compose = Boards::Compose.new(@project, actor: @user)
  end

  test "a board is made of project columns in the order given, then new columns" do
    qa = @compose.create!(name: "QA", column_ids: [ @done.id, @doing.id ], new_columns: [ { name: "Testing" } ])

    assert_equal "QA", qa.key
    assert_equal %w[Done Doing Testing], qa.ordered_columns.map(&:name)
    assert_equal [ @dev ], @done.reload.boards.where.not(id: qa.id).to_a
    assert_equal @project, @project.board_columns.find_by!(name: "Testing").project
    activity = @project.board_activities.find_by!(event_type: "board_created")
    assert_equal({ "board_id" => qa.id, "name" => "QA", "key" => "QA" }, activity.metadata)
    assert_equal @user, activity.actor
  end

  test "every refusal says what to fix, and leaves nothing behind" do
    refusals = {
      -> { @compose.create!(name: " dev ", column_ids: [ @done.id ]) } => "Dev already exists. Pick another name.",
      -> { @compose.create!(name: "Ops", key: "dev", column_ids: [ @done.id ]) } => "DEV is already used by Dev.",
      -> { @compose.create!(name: "Ops", key: "map", column_ids: [ @done.id ]) } => "MAP is reserved.",
      -> { @compose.create!(name: "Ops", key: "O", column_ids: [ @done.id ]) } => "Use 2–5 letters or digits.",
      -> { @compose.create!(name: "Дизайн", column_ids: [ @done.id ]) } => "Use 2–5 letters or digits.",
      -> { @compose.create!(name: " ", column_ids: [ @done.id ]) } => "Name is required.",
      -> { @compose.create!(name: "Ops", column_ids: []) } => "Add at least one column.",
      -> { @compose.create!(name: "Ops", new_columns: [ { name: "backlog" } ]) } =>
        "Backlog already exists on Dev. Pick another name."
    }

    refusals.each do |call, message|
      assert_no_difference -> { Board.count + BoardColumn.count + BoardActivity.count } do
        assert_equal message, assert_raises(Boards::Error, &call).message
      end
    end
  end

  test "a column id from another project is not found" do
    foreign = create(:board_column, board: create(:board, project: create(:project, :standalone)))

    assert_raises(ActiveRecord::RecordNotFound) { @compose.create!(name: "Ops", column_ids: [ foreign.id ]) }
  end

  test "no board is created in a project that has none" do
    empty = create(:project, :standalone)

    assert_raises(Boards::NoBoard) { Boards::Compose.new(empty).create!(name: "Ops", new_columns: [ { name: "A" } ]) }
  end

  test "an update replaces the columns, keeps them in the project and moves the version" do
    version = @dev.lock_version
    @compose.update!(@dev, version: version, column_ids: [ @done.id, @backlog.id ])

    assert_equal %w[Done Backlog], @dev.reload.ordered_columns.map(&:name)
    assert_operator @dev.lock_version, :>, version
    assert @doing.reload.persisted?
    assert_empty @doing.boards
  end

  test "an update renames the board and its key, and records both" do
    @compose.update!(@dev, version: @dev.lock_version, name: "Development", key: "dvl")

    assert_equal [ "Development", "DVL" ], [ @dev.reload.name, @dev.key ]
    metadata = @project.board_activities.find_by!(event_type: "board_updated").metadata
    assert_equal({ "board_id" => @dev.id, "name" => "Development", "key" => "DVL",
                   "previous_name" => "Dev", "previous_key" => "DEV" }, metadata)
  end

  test "an update from a stale version is refused and changes nothing" do
    stale = @dev.lock_version
    @compose.update!(@dev, version: stale, name: "Development")

    error = assert_raises(Boards::BoardConflict) do
      @compose.update!(@dev.reload, version: stale, column_ids: [ @done.id ])
    end

    assert_equal "Development changed since you loaded it. Reload and try again.", error.message
    assert_equal "board_conflict", error.code
    assert_equal %w[Backlog Doing Done], @dev.reload.ordered_columns.map(&:name)
  end

  test "an update keeps at least one column" do
    assert_raises(Boards::NoColumns) { @compose.update!(@dev, version: @dev.lock_version, column_ids: []) }
  end
end
