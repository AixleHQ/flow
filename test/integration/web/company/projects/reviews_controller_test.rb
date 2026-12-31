# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::ReviewsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD, name: "Dana Kim")
    @project = create(:project, company: @company, owner: @user)
    board = create(:board, project: @project)
    @task = create(:board_task, board_column: create(:board_column, board: board))
    @page = create(:page, :published, project: @project, title: "Launch plan")
    @gate = Gate.create!(board_task: @task, gate_type: "review", creator: @user)
    @review = create(:page_review, :gated, page: @page, board_task: @task, gate: @gate, note: "Check Q3")
    Bullet.enable = false
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "the addresses reviews had of their own lead to the page: a closed one opens on the version it was about" do
    get company_project_reviews_path(@project)
    assert_redirected_to company_project_pages_path(@project, tab: "needs-review")

    get company_project_review_path(@project, @review)
    assert_redirected_to company_project_page_path(@project, @page, review: @review.id)

    @review.update!(state: "completed")
    create(:page_version, page: @page, number: 2)
    @page.update!(latest_version: 2)
    get company_project_review_path(@project, @review)
    assert_redirected_to company_project_page_path(@project, @page, review: @review.id, v: 1)
  end

  test "a member's verdict closes a gated review and resolves the gate; notes keep their anchors" do
    post submit_company_project_review_path(@project, @review), params: {
      verdict: "needs_changes", note: "Shorter please", page_version: 1,
      notes: [ { label: "change", text: "Cut this", anchor: { selector: "p.intro", flowId: "intro" } } ]
    }

    assert_equal "Review submitted", flash[:notice]
    submission = @review.submissions.last
    assert_equal [ "Dana Kim", true, "flow", 1 ],
                 [ submission.reviewer_name, submission.verified?, submission.via.to_s, submission.page_version ]
    assert_equal [ { "label" => "change", "text" => "Cut this", "anchor" => { "selector" => "p.intro", "flow_id" => "intro" } } ],
                 submission.notes
    assert_equal [ "completed", "changes_requested" ], [ @review.reload.state, @review.verdict ]
    assert @gate.reload.resolved?
  end

  test "a member accepts a visitor's verdict, which closes the review and resolves the gate" do
    visitor = create(:page_review_submission, page_review: @review, reviewer_name: "Pat", verified: false, verdict: "looks_good")

    post accept_company_project_review_path(@project, @review), params: { submission_id: visitor.id }

    assert_equal "Verdict accepted", flash[:notice]
    assert_equal [ "completed", "approved", @user ], [ @review.reload.state, @review.verdict, @review.closed_by ]
    assert @gate.reload.resolved?
  end

  test "a verdict on an older version, a member's own or one they accept, waits for them to confirm it" do
    visitor = create(:page_review_submission, page_review: @review, reviewer_name: "Pat", verified: false,
                                              verdict: "looks_good", page_version: 1)
    create(:page_version, page: @page, number: 2)
    @page.update!(latest_version: 2)

    post submit_company_project_review_path(@project, @review), params: { verdict: "looks_good", page_version: 1 }
    assert_match(/Version 2 of this page is out/, flash[:alert])
    post accept_company_project_review_path(@project, @review), params: { submission_id: visitor.id }
    assert_match(/Version 2 of this page is out/, flash[:alert])
    assert @review.reload.open?
    assert @gate.reload.pending?

    post accept_company_project_review_path(@project, @review),
         params: { submission_id: visitor.id, confirm_older_version: true }
    assert_equal "Verdict accepted", flash[:notice]
    assert_equal [ "completed", 1 ], [ @review.reload.state, @review.submissions.last.page_version ]
  end

  test "a member confirms their own verdict on an older version" do
    create(:page_version, page: @page, number: 2)
    @page.update!(latest_version: 2)

    post submit_company_project_review_path(@project, @review),
         params: { verdict: "looks_good", page_version: 1, confirm_older_version: true }

    assert_equal "Review submitted", flash[:notice]
    assert_equal [ "completed", 1 ], [ @review.reload.state, @review.submissions.last.page_version ]
  end

  test "a closed review refuses more feedback, and an invalid note is refused with its reason" do
    post submit_company_project_review_path(@project, @review), params: { notes: [ { label: "change" } ] }
    assert_match(/each note needs a label/, flash[:alert])

    @review.update!(state: "completed")
    post submit_company_project_review_path(@project, @review), params: { verdict: "looks_good" }
    assert_equal "This review is closed", flash[:alert]
    assert_empty @review.submissions
  end

  test "a closed review is opened again as a new review of the same page" do
    session = create(:terminal_session, :agent_session, :running, user: @user, project: @project, mode: "interactive")
    @review.update!(state: "completed", session: session)

    post reopen_company_project_review_path(@project, @review)

    reopened = @page.reload.open_review
    assert_redirected_to company_project_page_path(@project, @page, review: reopened.id)
    assert_equal [ "Check Q3", session, "interactive" ], [ reopened.note, reopened.session, reopened.mode ]
  end

  test "a gated review opened again keeps the columns its gate sent the task to" do
    design = create(:board_column, board: @task.boards.first, name: "Design")
    @gate.update!(on_pass_column: design, status: "resolved")
    workflow = create(:workflow, scope: @project)
    run = create(:workflow_run, workflow: workflow, project: @project, user: @user, board_task: @task)
    session = create(:terminal_session, :agent_session, :running, user: @user, project: @project,
                                                                  mode: "non_interactive", initial_prompt: "go")
    create(:step_run, workflow_run: run, step: create(:step, workflow: workflow), terminal_session: session)
    @review.update!(state: "completed", session: session)

    post reopen_company_project_review_path(@project, @review)

    gate = @page.reload.open_review.gate
    assert_equal [ design, nil ], [ gate.on_pass_column, gate.on_fail_column ]
  end

  test "an open review is not reopened, nor one whose session is gone" do
    post reopen_company_project_review_path(@project, @review)
    assert_equal "This review is open", flash[:alert]

    @review.update!(state: "completed")
    post reopen_company_project_review_path(@project, @review)
    assert_match(/session that opened this review is gone/, flash[:alert])
    assert_nil @page.reload.open_review
  end

  test "an interactive review whose session has finished is not reopened: nothing would receive or close it" do
    @review.update!(state: "completed")
    finished = create(:terminal_session, :agent_session, user: @user, project: @project, mode: "interactive", state: "finished")
    interactive = create(:page_review, page: @page, session: finished, state: "completed")

    post reopen_company_project_review_path(@project, interactive)

    assert_match(/session that opened this review is gone/, flash[:alert])
    assert_nil @page.reload.open_review
  end

  test "feedback on an interactive review says whether it can reach the session that asked, and each submission shows how far it got" do
    @review.update!(state: "completed")
    ready = create(:terminal_session, :agent_session, user: @user, project: @project, mode: "interactive", state: "ready")
    interactive = create(:page_review, page: @page, session: ready)
    create(:page_review_submission, page_review: interactive, delivered_at: Time.zone.parse("2026-12-09 17:51"))

    post submit_company_project_review_path(@project, interactive), params: { verdict: "none", note: "Shorter intro" }
    assert_equal "Review submitted. It goes to the session that asked.", flash[:notice]

    get company_project_page_path(@project, @page)
    assert_inertia_props do |props|
      submissions = props[:reviews].find { |review| review[:id] == interactive.id }[:submissions]
      assert_equal %w[delivered waiting], submissions.pluck(:delivery)
      assert_equal "2026-12-09T17:51:00Z", submissions.first[:deliveredAt]
    end

    ready.update_column(:state, "finished")
    post submit_company_project_review_path(@project, interactive), params: { verdict: "none", note: "And the outro" }
    assert_equal "Review saved, but the session that asked has ended: no agent gets it.", flash[:notice]
  end
end
