# frozen_string_literal: true

require "test_helper"

class Boards::ResolverTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @dev = create(:board, project: @project, name: "Dev", key: "DEV", created_at: 2.days.ago)
    @ready = create(:board_column, board: @dev, name: "Ready")
    @resolver = Boards::Resolver.new(@project)
  end

  test "with one board, a call that needs a board gets it without naming it" do
    assert_equal @dev, @resolver.require!(nil)
  end

  test "with two boards, a call that needs a board and names none is refused with the list of boards" do
    create(:board, project: @project, name: "QA", key: "QA")

    error = assert_raises(Boards::BoardRequired) { Boards::Resolver.new(@project).require!(nil) }

    assert_equal 'board required: this project has Dev (DEV), QA (QA). Pass board: "<KEY>".', error.message
    assert_equal "board_required", error.code
  end

  test "a key is matched whatever its case, and an unknown one is refused with the list of boards" do
    assert_equal @dev, @resolver.find(" dev ")
    assert_nil @resolver.find(nil)

    error = assert_raises(Boards::UnknownBoard) { @resolver.find("ops") }
    assert_equal "no board OPS: this project has Dev (DEV).", error.message
  end

  test "a project with no board says how to make one" do
    error = assert_raises(Boards::NoBoard) { Boards::Resolver.new(create(:project, :standalone)).require!(nil) }

    assert_equal "no_board", error.code
  end

  test "a column off the named board is refused with the boards that hold it, or none" do
    qa = create(:board, project: @project, name: "QA", key: "QA")
    icebox = create(:board_column, project: @project, name: "Icebox")

    on_dev = assert_raises(Boards::ColumnOffBoard) { @resolver.check_column!(qa, @ready) }
    on_none = assert_raises(Boards::ColumnOffBoard) { @resolver.check_column!(qa, icebox) }

    assert_equal 'column "Ready" is not on board QA; it is on Dev (DEV).', on_dev.message
    assert_equal 'column "Icebox" is not on board QA; it is on no board.', on_none.message
    assert_equal @ready, @resolver.check_column!(@dev, @ready)
    assert_equal icebox, @resolver.check_column!(nil, icebox)
  end

  test "a column id of another project finds nothing" do
    other = create(:board_column, project: create(:project, :standalone), name: "Ready")

    assert_nil @resolver.column_by_id(other.id)
    assert_equal @ready, @resolver.column_by_id(@ready.id)
    assert_equal @ready, @resolver.column_by_name(" READY ")
  end

  test "a refused call is logged, and the same caller's next call of the tool logs its outcome" do
    create(:board, project: @project, name: "QA", key: "QA")
    resolver = Boards::Resolver.new(@project, tool: "create_board_column", caller_id: 7)
    lines = capture_log { assert_raises(Boards::BoardRequired) { resolver.require!(nil) } }
    assert_includes lines, '"event":"board_required"'

    retried = capture_log { Boards::Telemetry.track(tool: "create_board_column", caller_id: 7) { { exit_code: 0 } } }
    again = capture_log { Boards::Telemetry.track(tool: "create_board_column", caller_id: 7) { { exit_code: 0 } } }

    assert_includes retried, '"event":"board_required_retry"'
    assert_includes retried, '"outcome":"ok"'
    assert_not_includes again, "_retry"
  end

  test "a retry that fails again is logged as an error" do
    create(:board, project: @project, name: "QA", key: "QA")
    resolver = Boards::Resolver.new(@project, tool: "board_create_task", caller_id: 9)
    capture_log { assert_raises(Boards::BoardRequired) { resolver.require!(nil) } }

    retried = capture_log do
      assert_raises(Boards::BoardRequired) do
        Boards::Telemetry.track(tool: "board_create_task", caller_id: 9) { resolver.require!(nil) }
      end
    end

    assert_includes retried, '"outcome":"error"'
  end

  private

  def capture_log
    io = StringIO.new
    logger = ActiveSupport::Logger.new(io)
    original = Rails.logger
    Rails.logger = logger
    with_memory_cache { yield }
    io.string
  ensure
    Rails.logger = original
  end

  def with_memory_cache
    @cache ||= ActiveSupport::Cache::MemoryStore.new
    original = Rails.cache
    Rails.cache = @cache
    yield
  ensure
    Rails.cache = original
  end
end
