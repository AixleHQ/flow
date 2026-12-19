# frozen_string_literal: true

require "test_helper"

class Boards::ErrorsTest < ActiveSupport::TestCase
  setup do
    @project = create(:project, :standalone)
    @dev = create(:board, project: @project, name: "Dev", key: "DEV")
    [ "Ready for dev", "In progress", "Code review" ].each { |name| create(:board_column, board: @dev, name: name) }
  end

  test "each refusal carries its code and the contract's text" do
    cases = {
      Boards::BoardColumnRequired.new(@dev) => [ "column_required", "column required on board DEV: Ready for dev, In progress, Code review." ],
      Boards::LastBoard.new => [ "last_board", "Cannot delete the last board of this project." ],
      Boards::BoardNameTaken.new(@dev) => [ "name_taken", "Dev already exists. Pick another name." ],
      Boards::NoColumns.new => [ "no_columns", "Add at least one column." ],
      Boards::BoardConflict.new(@dev) => [ "board_conflict", "Dev changed since you loaded it. Reload and try again." ]
    }

    cases.each do |error, (code, message)|
      assert_equal [ code, message ], [ error.code, error.message ], error.class.name
    end
  end

  test "column required names the columns of every board" do
    error = Boards::ColumnRequired.new(@project)

    assert_equal "column_required", error.code
    assert_equal "column required: name one of these columns.\n#{Boards::Instructions.block(@project)}", error.message
  end
end
