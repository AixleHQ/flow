# frozen_string_literal: true

require "test_helper"

class Templates::PackageTest < ActiveSupport::TestCase
  def package(**sections)
    Templates::Package.new(definition: { "format_version" => 1, "namespace" => "acme", "slug" => "x", "version" => 1,
                                         "name" => "X" }.merge(sections.stringify_keys))
  end

  test "a package with only the one-board object reads as that board, keyed from its name" do
    columns = [ { "key" => "todo", "name" => "To do" }, { "key" => "done", "name" => "Done" } ]

    assert_equal [ { "name" => "Release train", "key" => "REL", "columns" => %w[todo done] } ],
                 package(board: { "name" => "Release train", "columns" => columns }).boards
    assert_equal [ { "name" => "Default", "key" => "DEF", "columns" => %w[todo done] } ],
                 package(board: { "columns" => columns }).boards
    assert_equal "DEF", package(board: { "name" => "Дизайн", "columns" => columns }).boards.sole["key"],
                 "a name that gives no key falls back to the first board's"
    assert_equal columns, package(board: { "columns" => columns }).columns
    assert_equal "board", package(board: { "columns" => columns }).kind
  end

  test "columns and boards win over the one-board object" do
    columns = [ { "key" => "todo", "name" => "To do" }, { "key" => "qa", "name" => "QA" } ]
    boards = [ { "name" => "Dev", "key" => "DEV", "columns" => %w[todo] }, { "name" => "QA", "key" => "QA", "columns" => %w[qa] } ]

    read = package(columns: columns, boards: boards, board: { "name" => "Old", "columns" => columns.first(1) })

    assert_equal [ columns, boards ], [ read.columns, read.boards ]
    assert_empty package.boards
    assert_empty package.columns
  end
end
