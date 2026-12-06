# frozen_string_literal: true

require "test_helper"

# Moving a waiting task on the board, or changing its priority, reorders the
# project's waiting sessions at once (docs/design/worker-priorities.md §6.2,
# UC-4.10), through the endpoints the board calls.
class Api::V1::Projects::Board::TasksQueueOrderTest < ActionDispatch::IntegrationTest
  setup do
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    with_company_limit(@company, 1)
    SessionAdmissionService.enqueue!(create(:terminal_session, user: @owner, project: @project))
    SessionAdmissionService.drain!

    board = create(:board, project: @project)
    @build, @review = create_list(:board_column, 2, board: board)
    @first, @second = 2.times.map { |i| create(:board_task, board: board, board_column: @build, position: i) }
    @waiting = [ @first, @second ].map { |task| session_for(task) }
    sign_in_as(@owner)
  end

  def session_for(task)
    session = create(:terminal_session, user: @owner, project: @project, session_type: "workflow_step")
    run = create(:workflow_run, project: @project, user: @owner, board_task: task)
    create(:step_run, workflow_run: run, terminal_session: session)
    SessionAdmissionService.enqueue!(session)
  end

  def next_grant
    SessionAdmissionService.release!(SessionAdmission.occupied.sole)
    SessionAdmission.find(SessionAdmissionService.drain!.sole)
  end

  test "UC-4.10: under furthest along, moving a waiting task to a later column starts its session first" do
    @project.update!(queue_order: :furthest_along)

    patch move_api_v1_project_task_path(@project, @second), params: { column_id: @review.id, position: 0 }, as: :json

    assert_response :success
    assert_equal @waiting.last, next_grant
  end

  test "UC-4.10: under task priority, raising a waiting task's priority starts its session first" do
    @project.update!(queue_order: :task_priority)

    patch api_v1_project_task_path(@project, @second), params: { board_task: { priority: "critical" } }, as: :json

    assert_response :success
    assert_equal @waiting.last, next_grant
  end
end
