# frozen_string_literal: true

require "test_helper"

class BoardFields::FilterTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    owner = create(:user, company: company)
    project = create(:project, company: company, owner: owner)
    @board = Board.create!(name: "Board", project: project)
    column = BoardColumn.create!(name: "Intake", board: @board, position: 1)
    @board.board_fields.create!(label: "Start", field_type: "date")
    @board.board_fields.create!(label: "Hours", field_type: "number")
    @board.board_fields.create!(label: "Stage", field_type: "enum", options: [ "pilot", "live", "it's done" ])
    @board.board_fields.create!(label: "Notes", field_type: "text")

    @early = task(column, "Early", "start" => "2026-12-20", "hours" => 12, "stage" => "pilot", "notes" => "x' OR 1=1 --")
    @late = task(column, "Late", "start" => "2027-01-05", "hours" => 4.5, "stage" => "it's done", "notes" => "50% done")
    @blank = task(column, "Blank", {})
    other_board = Board.create!(name: "Other", project: create(:project, company: company, owner: owner))
    other_board.board_fields.create!(label: "Hours", field_type: "number")
  end

  test "compares dates and numbers, matches text and choices, and finds empty fields" do
    assert_equal %w[Early], titles("start" => { "lte" => "2026-12-31" })
    assert_equal %w[Late], titles("start" => { "gt" => "2026-12-20" })
    assert_equal %w[Early Late], titles("start" => { "gte" => "2026-12-20", "lt" => "2027-02-01" })
    assert_equal %w[Early], titles("hours" => { "gt" => 5 })
    assert_equal %w[Late], titles("hours" => { "lte" => "4.5" })
    assert_equal %w[Early], titles("hours" => 12)
    assert_equal %w[Late], titles("stage" => "it's done")
    assert_equal %w[Early Late], titles("stage" => %w[pilot it's\ done])
    assert_equal %w[Late], titles("stage" => { "in" => [ "it's done", "live" ] })
    assert_equal %w[Late], titles("notes" => { "contains" => "50%" })
    assert_equal %w[Blank], titles("start" => { "empty" => true })
    assert_equal %w[Early Late], titles("hours" => { "empty" => "false" })
    assert_equal %w[Early], titles("stage" => "pilot", "hours" => { "gte" => 10 })
  end

  test "a value written as SQL is matched as the text it is" do
    assert_equal %w[Early], titles("notes" => "x' OR 1=1 --")
    assert_empty titles("notes" => "' OR '1'='1")
    assert_empty titles("notes" => { "contains" => "'; DROP TABLE board_tasks; --" })
    assert_equal 3, BoardTask.where(board: @board).count
  end

  test "a key that is not a field of the board, or an operator that is not known, is refused before any SQL" do
    [
      { "start' OR '1'='1" => "2026-12-20" },
      { "field_values" => "x" },
      { "start" => { "lte; DROP TABLE board_tasks" => "2026-12-31" } },
      { "start" => { ">=" => "2026-12-31" } },
      { "notes" => { "gt" => "a" } },
      { "stage" => { "contains" => "pil" } },
      { "start" => { "empty" => "maybe" } },
      { "start" => {} }
    ].each do |conditions|
      assert_raises(BoardFields::Filter::Invalid, conditions.inspect) { apply(conditions) }
    end
  end

  test "a value its field could not hold is refused before any SQL" do
    [
      { "start" => "2026-12-20' OR '1'='1" },
      { "start" => { "lte" => "tomorrow" } },
      { "hours" => "1 OR 1=1" },
      { "hours" => { "gt" => "1); DROP TABLE board_tasks; --" } },
      { "stage" => "pilot' OR 'a'='a" },
      { "stage" => { "in" => [ "pilot", "nope" ] } },
      { "stage" => { "in" => "pilot" } },
      { "notes" => "" }
    ].each do |conditions|
      assert_raises(BoardFields::Filter::Invalid, conditions.inspect) { apply(conditions) }
    end
  end

  test "a number stored as text by hand never breaks the numeric comparison" do
    @blank.update_column(:field_values, { "hours" => "lots" })

    assert_equal %w[Early Late], titles("hours" => { "gte" => 0 })
  end

  test "an empty or missing filter leaves the scope as it was" do
    assert_equal %w[Blank Early Late], titles({})
    assert_equal %w[Blank Early Late], titles(nil)
  end

  private

  def task(column, title, values)
    BoardTask.create!(title: title, board: @board, board_column: column).tap do |t|
      t.assign_fields(values)
      t.save!
    end
  end

  def apply(conditions)
    BoardFields::Filter.apply(@board.board_tasks, board: @board, conditions: conditions)
  end

  def titles(conditions)
    apply(conditions).pluck(:title).sort
  end
end
