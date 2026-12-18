# frozen_string_literal: true

require "test_helper"

class TaskDetailResourceTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    @epic = create(:board_task, board: @board, board_column: @column, task_type: :epic, title: "Checkout revamp")
  end

  test "child_tasks names an epic's children in board order" do
    second = create(:board_task, board: @board, board_column: @column, parent_task: @epic,
      title: "Add card form", task_type: :story, position: 2)
    first = create(:board_task, board: @board, board_column: @column, parent_task: @epic,
      title: "Add address form", task_type: :bug, position: 1)

    children = TaskDetailResource.new(@epic.reload).to_h["childTasks"]

    assert_equal [ { "id" => first.id, "number" => first.number, "title" => "Add address form", "taskType" => "bug" },
                   { "id" => second.id, "number" => second.number, "title" => "Add card form", "taskType" => "story" } ],
                 children
  end

  test "the agent-facing payload keeps the children in the Ruby spelling" do
    child = create(:board_task, board: @board, board_column: @column, parent_task: @epic,
      title: "Add card form", task_type: :story, position: 1)

    children = TaskDetailResource.new(@epic.reload, params: { snake_keys: true }).to_h["child_tasks"]

    assert_equal [ { id: child.id, number: child.number, title: "Add card form", task_type: "story" } ], children
  end

  test "a task's field values keep their keys as written, through the Inertia prop transform too" do
    @project.board_fields.create!(label: "Start date", field_type: "date")
    @epic.update!(field_values: { "start_date" => "2026-12-20" })

    assert_equal({ "start_date" => "2026-12-20" },
                 DeepKeyCamelizer.call(TaskDetailResource.new(@epic.reload).to_h)["fields"])
  end

  test "parent_task_number is the parent's board number" do
    child = create(:board_task, board: @board, board_column: @column, parent_task: @epic)

    assert_equal @epic.number, TaskDetailResource.new(child).to_h["parentTaskNumber"]
    assert_nil TaskDetailResource.new(@epic).to_h["parentTaskNumber"]
  end

  test "a task without children serializes an empty child list" do
    task = create(:board_task, board: @board, board_column: @column)

    assert_equal [], TaskDetailResource.new(task).to_h["childTasks"]
  end

  test "pages lists the live pages made for the task, with whether a review is open" do
    task = create(:board_task, board: @board, board_column: @column)
    page = create(:page, :published, project: @project, board_task: task, title: "Launch plan")
    create(:page_review, page: page)
    create(:page, :off, project: @project, board_task: task)

    assert_equal [ { "id" => page.id, "title" => "Launch plan", "latestVersion" => 1, "reviewOpen" => true } ],
                 TaskDetailResource.new(task).to_h["pages"]
  end
end
