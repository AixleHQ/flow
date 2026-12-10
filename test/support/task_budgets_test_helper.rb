# frozen_string_literal: true

# Shared setup of the task budget tests: a task on a board, a workflow, and runs
# with sessions that report usage.
module TaskBudgetsTestHelper
  def setup_budget_task
    company = create(:company)
    @user = create(:user, :admin, company: company)
    @project = create(:project, company: company, owner: @user)
    @board = create(:board, project: @project)
    @task = create(:board_task, board: @board, board_column: create(:board_column, board: @board))
    @workflow = create(:workflow, scope: @project, name: "QA agent")
  end

  # A run of the task with one step run whose session reported `cost_cents` and `tokens`.
  def budget_run(state: "completed", workflow: @workflow, seconds: nil, cost_cents: 0, tokens: 0, **attributes)
    attributes = { execution_started_at: seconds.seconds.ago, completed_at: (Time.current if state.in?(%w[completed failed cancelled])) }.merge(attributes) if seconds
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: @task, state: state, **attributes)
    session = create(:terminal_session, user: @user)
    create(:step_run, workflow_run: run, step: create(:step, workflow: workflow), terminal_session: session)
    UsageStatistic.create!(terminal_session: session, cost_cents: cost_cents, input_tokens: tokens)
    run
  end
end
