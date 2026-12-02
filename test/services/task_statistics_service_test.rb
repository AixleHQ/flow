# frozen_string_literal: true

require "test_helper"

class TaskStatisticsServiceTest < ActiveSupport::TestCase
  setup do
    company = create(:company)
    @user = create(:user, :admin, company: company)
    @project = create(:project, company: company, owner: @user)
    board = create(:board, project: @project)
    @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    @workflow = create(:workflow, scope: @project, name: "Review")
  end

  test "run time counts each run once, from its first step leaving the queue" do
    freeze_time do
      run = create(:workflow_run, :completed, workflow: @workflow, project: @project, user: @user, board_task: @task,
                                              started_at: 1.hour.ago, execution_started_at: 10.minutes.ago,
                                              completed_at: Time.current)
      2.times { create(:step_run, workflow_run: run, step: create(:step, workflow: @workflow)) }
      create(:workflow_run, :cancelled, workflow: @workflow, project: @project, user: @user, board_task: @task,
                                        started_at: 1.hour.ago, execution_started_at: nil, completed_at: Time.current)

      result = TaskStatisticsService.new(task: @task).call

      assert_equal 10.minutes.to_i, result.time_totals[:total_duration_seconds]
      assert_equal [ [ "Review", 10.minutes.to_i ] ], result.workflow_breakdowns.map { |w| [ w.workflow_name, w.duration_seconds ] }
    end
  end

  test "carries the tool usage of the task" do
    step_run = create(:step_run, workflow_run: create(:workflow_run, workflow: @workflow, project: @project, user: @user,
                                                                       board_task: @task),
                                 step: create(:step, workflow: @workflow))
    SessionToolStat.create!(terminal_session: create(:terminal_session, user: @user), step_run: step_run,
                            tool_name: "tracker_get", calls: 2, failures: 1, duration_ms: 30,
                            first_called_at: Time.current, last_called_at: Time.current)

    result = TaskStatisticsService.new(task: @task).call

    assert_equal [ [ "tracker_get", 2, 1, 30 ] ],
                 result.tool_usage.totals.map { |t| [ t.tool_name, t.calls, t.failures, t.duration_ms ] }
  end
end
