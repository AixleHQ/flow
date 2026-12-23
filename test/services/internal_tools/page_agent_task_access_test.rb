# frozen_string_literal: true

require "test_helper"

module InternalTools
  class PageAgentTaskAccessTest < ActiveSupport::TestCase
    setup do
      @owner = create(:user, :with_company)
      @project = create(:project, company: @owner.companies.first, owner: @owner)
      @board = create(:board, project: @project)
      column = create(:board_column, board: @board)
      @task = create(:board_task, board: @board, board_column: column, title: "Launch plan")
      @other = create(:board_task, board: @board, board_column: column)
      @page = create(:page, :published, project: @project, board_task: @task)
      @session = create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: "interactive",
                                                                     metadata: { "page_id" => @page.id })
    end

    def call(tool, **params)
      tool.new(params: params, session: TerminalSession.find(@session.id)).execute
    end

    test "the board tools reach the page's own task without a workflow run, comments posted under the session's user" do
      create(:task_comment, board_task: @task, author: @owner, body: "Please add Q3")

      task = JSON.parse(call(BoardGetTask)[:stdout])
      comments = call(BoardGetComments)
      result = call(BoardAddComment, body: "Q3 is on the page now", task_number: @task.number)

      assert_equal [ @task.id, "Launch plan" ], task.values_at("id", "title")
      assert_equal 0, comments[:exit_code], comments[:stderr]
      assert_includes comments[:stdout], "Please add Q3"
      assert_equal 0, result[:exit_code], result[:stderr]
      comment = @task.task_comments.last
      assert_equal [ "Q3 is on the page now", @owner, "agent" ], [ comment.body, comment.author, comment.author_type.to_s ]
    end

    test "any other task is out of reach, and a page without a task reaches none" do
      assert_equal "A page's agent reaches only its page's task, ##{@task.number}",
                   call(BoardGetTask, task_number: @other.number)[:stderr]
      assert_equal "A page's agent reaches only its page's task, ##{@task.number}",
                   call(BoardAddComment, body: "Hi", task_id: @other.id)[:stderr]

      @page.update!(board_task: nil)
      assert_equal "This page belongs to no task", call(BoardGetTask)[:stderr]
      assert_empty @other.task_comments
    end

    test "a move takes the page's own task to the column and starts that column's workflow" do
      binding = auto_column("Build")

      run = nil
      enqueue = lambda do |workflow:, project:, user:, task:, **|
        run = create(:workflow_run, workflow: workflow, project: project, user: user, board_task: task)
      end
      WorkflowService.stubs(:dispatch_or_leave_to_relay)
      result = WorkflowService.stub(:enqueue, enqueue) { call(BoardMoveTask, column_name: "Build") }

      assert_equal 0, result[:exit_code], result[:stderr]
      assert_equal binding.board_column, @task.reload.board_column
      assert_equal [ binding.workflow, @owner, @task ], [ run.workflow, run.user, run.board_task ]
      assert_nil JSON.parse(result[:stdout])["column_workflow"]
      assert_equal [ @owner, "agent" ], [ @task.column_transitions.last.actor, @task.column_transitions.last.actor_type.to_s ]
    end

    test "a move that starts no workflow because the task waits on a gate says so" do
      auto_column("Build")
      @task.gates.create!(gate_type: "github_checks_completed", creator: @owner)

      result = call(BoardMoveTask, column_name: "Build")

      assert_equal 0, result[:exit_code], result[:stderr]
      assert_equal "not started: the task is waiting on a pending gate", JSON.parse(result[:stdout])["column_workflow"]
    end

    test "a move reaches no other task, and none from a page without a task" do
      auto_column("Build")

      assert_equal "A page's agent reaches only its page's task, ##{@task.number}",
                   call(BoardMoveTask, column_name: "Build", task_number: @other.number)[:stderr]
      @page.update!(board_task: nil)
      assert_equal "This page belongs to no task", call(BoardMoveTask, column_name: "Build")[:stderr]
      assert_not_equal "Build", @other.reload.board_column.name
    end

    def auto_column(name)
      workflow = create(:workflow, scope: @project)
      create(:step, workflow: workflow, allow_non_interactive: true)
      ColumnWorkflowBinding.create!(board_column: create(:board_column, board: @board, name: name),
                                    workflow: workflow, trigger_mode: :auto, cooldown_seconds: 0)
    end
  end
end
