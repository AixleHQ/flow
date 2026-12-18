# frozen_string_literal: true

require "test_helper"

class BoardFieldTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    owner = create(:user, company: company)
    @project = create(:project, company: company, owner: owner)
    @board = create(:board, project: @project, name: "Board")
    @column = create(:board_column, board: @board, name: "Intake", position: 1)
  end

  test "a field takes its key from its label and is appended to the project's fields" do
    first = @project.board_fields.create!(label: "Start date", field_type: "date")
    second = @project.board_fields.create!(label: "2nd opinion?", field_type: "text")

    assert_equal [ "start_date", 1 ], [ first.key, first.position ]
    assert_equal [ "field_2nd_opinion", 2 ], [ second.key, second.position ]
  end

  test "a key holds only lowercase letters, digits and underscores, and is unique in the project" do
    %w[Start start-date start\ date 1st start_date'--].each do |key|
      field = @project.board_fields.build(key: key, label: "Start", field_type: "date")
      assert_not field.valid?, "#{key.inspect} should be refused"
      assert field.errors.key?(:key)
    end

    @project.board_fields.create!(key: "start", label: "Start", field_type: "date")
    duplicate = @project.board_fields.build(key: "start", label: "Start again", field_type: "date")
    assert_not duplicate.valid?
  end

  test "the database refuses a key the model would refuse" do
    field = @project.board_fields.create!(key: "start", label: "Start", field_type: "date")

    assert_raises(ActiveRecord::StatementInvalid) { field.update_column(:key, "start' OR 1=1") }
  end

  test "a field keeps its key, and keeps its type while a task holds a value" do
    field = @project.board_fields.create!(label: "Hours", field_type: "number")
    task = BoardTask.create!(title: "T", board_column: @column)

    assert_not field.update(key: "effort")
    field.restore_attributes
    assert field.update(field_type: "text")

    task.assign_fields("hours" => "x")
    task.save!
    assert_not field.update(field_type: "number")
    assert_match(/cannot change while tasks hold a value/, field.errors.full_messages.to_sentence)
  end

  test "an enum field needs choices and only an enum field takes them" do
    assert_not @project.board_fields.build(label: "Stage", field_type: "enum", options: []).valid?
    assert_not @project.board_fields.build(label: "Notes", field_type: "text", options: [ "a" ]).valid?
    assert_not @project.board_fields.build(label: "Kind", field_type: "url").valid?

    stage = @project.board_fields.create!(label: "Stage", field_type: "enum", options: [ " pilot ", "pilot", "live" ])
    assert_equal %w[pilot live], stage.options
  end

  test "cast turns what a person or an agent sends into the stored value" do
    date = @project.board_fields.create!(label: "Start", field_type: "date")
    number = @project.board_fields.create!(label: "Hours", field_type: "number")
    stage = @project.board_fields.create!(label: "Stage", field_type: "enum", options: %w[pilot live])
    notes = @project.board_fields.create!(label: "Notes", field_type: "text")

    assert_equal "2026-12-20", date.cast("2026-12-20")
    assert_equal "2026-12-20", date.cast(Date.new(2026, 12, 20))
    assert_equal 12, number.cast("12")
    assert_in_delta 4.5, number.cast("4.50")
    assert_equal 7, number.cast(7.0)
    assert_equal "live", stage.cast("live")
    assert_equal "12", notes.cast(12)
    assert_nil notes.cast("  ")
    assert_nil date.cast(nil)

    [
      [ date, "2026-02-30" ], [ date, "20/12/2026" ], [ date, "2026-12-20' OR '1'='1" ],
      [ number, "1; DROP TABLE users" ], [ number, "1e3" ], [ number, 10**15 ], [ number, Float::NAN ], [ number, true ],
      [ stage, "Live" ], [ stage, [ "live" ] ], [ notes, "x" * 2001 ], [ notes, { "a" => 1 } ]
    ].each do |field, value|
      assert_raises(BoardField::InvalidValue, "#{field.key} should refuse #{value.inspect}") { field.cast(value) }
    end
  end

  test "removing a choice clears it from the tasks that held it, and deleting a field clears its values" do
    stage = @project.board_fields.create!(label: "Stage", field_type: "enum", options: %w[pilot live])
    @project.board_fields.create!(label: "Hours", field_type: "number")
    piloted = BoardTask.create!(title: "A", board_column: @column)
    piloted.assign_fields("stage" => "pilot", "hours" => 3)
    piloted.save!
    live = BoardTask.create!(title: "B", board_column: @column)
    live.assign_fields("stage" => "live")
    live.save!

    stage.update!(options: %w[live])
    assert_equal({ "hours" => 3 }, piloted.reload.field_values)
    assert_equal({ "stage" => "live" }, live.reload.field_values)

    stage.destroy!
    assert_equal({}, live.reload.field_values)
    assert_equal({ "hours" => 3 }, piloted.reload.field_values)
  end

  test "a project holds a bounded number of fields" do
    BoardField::MAX_PER_PROJECT.times { |i| @project.board_fields.create!(key: "f#{i}", label: "F#{i}", field_type: "text") }

    extra = @project.board_fields.build(label: "One more", field_type: "text")
    assert_not extra.valid?
    assert_includes extra.errors.full_messages.to_sentence, "A project holds 50 task fields at most"
  end
end
