# frozen_string_literal: true

require "test_helper"

class BoardContextResolverTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board, position: 1)
    @task = create(:board_task, board: @board, board_column: @column)

    workflow = create(:workflow, scope: @project)
    step = create(:step, workflow: workflow)
    @workflow_run = create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: @task)
    @step_run = create(:step_run, workflow_run: @workflow_run, step: step)

    @session = create(:terminal_session, :running, :agent_session,
      user: @user, project: @project, initial_prompt: "do work")
    @step_run.update!(terminal_session: @session)
    @session.reload
  end

  test "resolves the project of the workflow run's task" do
    assert_equal @project, BoardContextResolver.project(@session)
  end

  test "resolves the session's project when the run has no task" do
    workflow = create(:workflow, scope: @project)
    step = create(:step, workflow: workflow)
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: nil)
    sr = create(:step_run, workflow_run: run, step: step)

    session = create(:terminal_session, :running, :agent_session,
      user: @user, project: @project, initial_prompt: "do work")
    sr.update!(terminal_session: session)
    session.reload

    assert_equal @project, BoardContextResolver.project(session)
  end

  test "resolves a project that has no board" do
    project_no_board = create(:project, company: @company, owner: @user)
    session = create(:terminal_session, :running, :agent_session,
      user: @user, project: project_no_board, initial_prompt: "do work")

    assert_equal project_no_board, BoardContextResolver.project(session)
  end

  test "returns nil for a session without a project" do
    session = create(:terminal_session, :running, :agent_session, user: @user, project: nil, initial_prompt: "do work")

    assert_nil BoardContextResolver.project(session)
  end
end
