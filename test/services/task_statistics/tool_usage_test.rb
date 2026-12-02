# frozen_string_literal: true

require "test_helper"

module TaskStatistics
  class ToolUsageTest < ActiveSupport::TestCase
    setup do
      company = create(:company)
      @user = create(:user, :admin, company: company)
      @project = create(:project, company: company, owner: @user)
      board = create(:board, project: @project)
      @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
      @workflow = create(:workflow, scope: @project, name: "Implement")
      @step = create(:step, workflow: @workflow, name: "Code")
    end

    def run_for(task, workflow: @workflow)
      create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: task)
    end

    def stat(step_run, session, tool, calls:, failures: 0, duration_ms: 0)
      SessionToolStat.create!(terminal_session: session, step_run: step_run, tool_name: tool, calls: calls,
                              failures: failures, duration_ms: duration_ms,
                              first_called_at: Time.current, last_called_at: Time.current)
    end

    test "a task without rows has empty arrays" do
      result = ToolUsage.new(task: @task).call

      assert_empty result.totals
      assert_empty result.workflows
    end

    test "sums a retried step's two sessions under the step and the task" do
      step_run = create(:step_run, workflow_run: run_for(@task), step: @step)
      first = create(:terminal_session, user: @user)
      second = create(:terminal_session, user: @user)
      stat(step_run, first, "tracker_get", calls: 2, failures: 1, duration_ms: 300)
      stat(step_run, second, "tracker_get", calls: 3, duration_ms: 200)
      stat(step_run, second, "board_list_tasks", calls: 1, duration_ms: 50)

      result = ToolUsage.new(task: @task).call

      assert_equal [ [ "tracker_get", 5, 1, 500 ], [ "board_list_tasks", 1, 0, 50 ] ],
                   result.totals.map { |t| [ t.tool_name, t.calls, t.failures, t.duration_ms ] }
      workflow = result.workflows.sole
      assert_equal "Implement", workflow.workflow_name
      assert_equal result.totals.map(&:to_h), workflow.tools.map(&:to_h)
      step = workflow.steps.sole
      assert_equal "Code", step.step_name
      assert_equal result.totals.map(&:to_h), step.tools.map(&:to_h)
    end

    test "splits two workflows and ignores another task's rows" do
      other_workflow = create(:workflow, scope: @project, name: "Review")
      other_step = create(:step, workflow: other_workflow, name: "Check")
      mine_a = create(:step_run, workflow_run: run_for(@task), step: @step)
      mine_b = create(:step_run, workflow_run: run_for(@task, workflow: other_workflow), step: other_step)
      other_task = create(:board_task, board: @task.board, board_column: @task.board_column)
      theirs = create(:step_run, workflow_run: run_for(other_task), step: @step)
      session = create(:terminal_session, user: @user)
      stat(mine_a, session, "a_tool", calls: 1)
      stat(mine_b, session, "b_tool", calls: 4)
      stat(theirs, session, "c_tool", calls: 9)
      stat(nil, session, "d_tool", calls: 7)

      result = ToolUsage.new(task: @task).call

      assert_equal %w[b_tool a_tool], result.totals.map(&:tool_name)
      assert_equal [ [ "Implement", %w[a_tool] ], [ "Review", %w[b_tool] ] ],
                   result.workflows.sort_by(&:workflow_name).map { |w| [ w.workflow_name, w.tools.map(&:tool_name) ] }
    end
  end
end
