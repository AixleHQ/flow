# frozen_string_literal: true

require "test_helper"

class Web::Company::Projects::ReviewsControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD, name: "Dana Kim")
    @project = create(:project, company: @company, owner: @user)
    board = create(:board, project: @project)
    @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
    @page = create(:page, :published, project: @project, title: "Launch plan")
    @gate = Gate.create!(board_task: @task, gate_type: "review", creator: @user)
    @review = create(:page_review, :gated, page: @page, board_task: @task, gate: @gate, note: "Check Q3")
    Bullet.enable = false
    sign_in_as(@user)
  end

  teardown { Bullet.enable = true }

  test "index lists the project's reviews and which the member has reviewed" do
    reviewed = create(:page_review, page: create(:page, :published, project: @project))
    create(:page_review_submission, page_review: reviewed, user: @user, verified: true)

    get company_project_reviews_path(@project)

    assert_inertia_page "Projects/Reviews/ReviewsPage"
    assert_inertia_props do |props|
      by_id = props[:reviews].index_by { |review| review[:id] }
      assert_equal [ false, true ], [ by_id[@review.id][:reviewedByMe], by_id[reviewed.id][:reviewedByMe] ]
    end
  end

  test "show frames the page from its own origin and lets a member close a gated review" do
    get company_project_review_path(@project, @review)

    assert_inertia_page "Projects/Reviews/ReviewScreen"
    assert_inertia_props do |props|
      assert props[:canClose]
      assert props[:canvasUrl].start_with?("https://#{@page.public_id}-c.pages.test/v/1/")
      assert_equal 1, props[:canvasVersion]
      assert_equal "Check Q3", props[:review][:note]
    end
    assert_not_includes response.body, @page.password
  end

  test "show lists the reviewed version's documents, each with its viewer's address on the canvas origin" do
    @page.latest.update!(manifest: [ { "path" => "index.html" }, { "path" => "documents/report.docx" } ])

    get company_project_review_path(@project, @review)

    assert_inertia_props do |props|
      document = props[:documents].sole
      assert_equal [ "documents/report.docx", "report.docx", "docx" ], document.values_at(:path, :name, :kind)
      assert document[:url].start_with?("https://#{@page.public_id}-c.pages.test/v/1/")
      assert document[:url].end_with?("/documents/report.docx?view=document")
    end
  end

  test "opening a review reads what the Inbox said about it" do
    item = create(:notification, user: @user, company: @company, project: @project, kind: "review.requested",
                                 subject: @review, params: { "review_id" => @review.id, "page_title" => "Launch plan" })

    get company_project_review_path(@project, @review)

    assert_not item.reload.unread?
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
    assert_redirected_to company_project_review_path(@project, reopened)
    assert_equal [ "Check Q3", session, "interactive" ], [ reopened.note, reopened.session, reopened.mode ]
  end

  test "a gated review opened again keeps the columns its gate sent the task to" do
    design = create(:board_column, board: @task.board, name: "Design")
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

    get company_project_review_path(@project, interactive)
    assert_inertia_props do |props|
      assert_equal %w[delivered waiting], props[:submissions].pluck(:delivery)
      assert_equal "2026-12-09T17:51:00Z", props[:submissions].first[:deliveredAt]
    end

    ready.update_column(:state, "finished")
    post submit_company_project_review_path(@project, interactive), params: { verdict: "none", note: "And the outro" }
    assert_equal "Review saved, but the session that asked has ended: no agent gets it.", flash[:notice]
  end

  test "a review closed when its session ended says so" do
    @review.update!(state: "completed", closed_reason: "session_ended", closed_at: Time.current)

    get company_project_review_path(@project, @review)

    assert_inertia_props { |props| assert_equal "session_ended", props[:review][:closedReason] }
  end
end
