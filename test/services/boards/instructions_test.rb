# frozen_string_literal: true

require "test_helper"

class Boards::InstructionsTest < ActiveSupport::TestCase
  test "lists each board's columns in board order, then the columns on no board" do
    project = create(:project, :standalone)
    dev = create(:board, project: project, name: "Dev", key: "DEV", created_at: 2.days.ago)
    qa = create(:board, project: project, name: "QA", key: "QA", created_at: 1.day.ago)
    create(:board, project: project, name: "Ops", key: "OPS")
    %w[Ready\ for\ dev In\ progress Code\ review].each { |name| create(:board_column, board: dev, name: name) }
    handoff = create(:board_column, board: dev, name: "Ready for QA")
    qa.place!(handoff)
    create(:board_column, board: qa, name: "Testing")
    create(:board_column, project: project, name: "Icebox")

    assert_equal <<~TEXT.chomp, Boards::Instructions.block(project)
      ### Boards
      - Dev (DEV): Ready for dev, In progress, Code review, Ready for QA
      - QA (QA): Ready for QA, Testing
      - Ops (OPS): no columns
      - Not on any board: Icebox
      Column names are unique in this project. Name a column when you create a task.
    TEXT
  end
end
