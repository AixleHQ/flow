# frozen_string_literal: true

require "test_helper"

module InternalTools
  class ReviewToolsTest < ActiveSupport::TestCase
    setup do
      @company = create(:company, interactive_pages_enabled: true)
      @owner = create(:user, company: @company, name: "Dana Kim")
      @project = create(:project, company: @company, owner: @owner, interactive_pages_enabled: true)
      board = create(:board, project: @project)
      @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
      @workflow = create(:workflow, scope: @project)
      @step = create(:step, workflow: @workflow)
      @page = create(:page, :published, project: @project)
    end

    def step_session(mode)
      run = create(:workflow_run, workflow: @workflow, project: @project, user: @owner, board_task: @task)
      step_run = create(:step_run, workflow_run: run, step: @step)
      session = create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: mode,
                                                                     initial_prompt: "go")
      step_run.update!(terminal_session: session)
      create(:session_page, page: @page, terminal_session: session, access: "edit")
      session.reload
    end

    def call(tool, session, **params)
      tool.new(params: params, session: TerminalSession.find(session.id)).execute
    end

    def payload(result)
      assert_equal 0, result[:exit_code], result[:stderr]
      JSON.parse(result[:stdout])
    end

    # == request_review ==

    test "request_review opens a review on a page the session edits; an automatic step's task waits on a gate" do
      data = payload(call(RequestReview, step_session("non_interactive"), page_id: @page.public_id, note: "Check Q3"))

      review = PageReview.find(data["review_id"])
      assert_equal [ "gated", true, @page.url ], data.values_at("mode", "gate", "url")
      assert_equal [ "Check Q3", @task ], [ review.note, review.gate.board_task ]
    end

    test "request_review refuses a page it cannot edit, a second open review, and a page's own agent" do
      reader = step_session("interactive")
      reader.session_pages.update_all(access: "read")
      assert_equal "No page with that id that this session can edit", call(RequestReview, reader, page_id: @page.public_id)[:stderr]

      session = step_session("interactive")
      payload(call(RequestReview, session, page_id: @page.public_id))
      assert_equal "A review of this page is already open", call(RequestReview, session, page_id: @page.public_id)[:stderr]

      agent = create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: "interactive",
                                                                   metadata: { "page_id" => @page.id })
      assert_equal "A page's own agent cannot open reviews", call(RequestReview, agent, page_id: @page.public_id)[:stderr]
    end

    # == review_complete ==

    test "review_complete closes the review this interactive session opened, as its owner, with the verdict given" do
      session = step_session("interactive")
      review_id = payload(call(RequestReview, session, page_id: @page.public_id))["review_id"]

      data = payload(call(ReviewComplete, session, page_id: @page.public_id, verdict: "approved"))

      review = PageReview.find(review_id)
      assert_equal({ "page_id" => @page.public_id, "review_id" => review_id, "state" => "completed", "verdict" => "approved" }, data)
      assert_equal [ "completed", "approved", @owner ], [ review.state, review.verdict, review.closed_by ]
    end

    test "review_complete works from the session that continued the opener after a restore" do
      opener = step_session("interactive")
      payload(call(RequestReview, opener, page_id: @page.public_id))
      continued = create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: "interactive",
                                                                       restored_from_session: opener)

      payload(call(ReviewComplete, continued, page_id: @page.public_id))

      assert @page.reviews.last.completed?
    end

    test "review_complete refuses an automatic session, another session's review, a bad verdict and no open review" do
      automatic = step_session("non_interactive")
      assert_equal "Only an interactive session's person closes a review",
                   call(ReviewComplete, automatic, page_id: @page.public_id)[:stderr]

      interactive = step_session("interactive")
      assert_equal "No open review on that page", call(ReviewComplete, interactive, page_id: @page.public_id)[:stderr]

      payload(call(RequestReview, step_session("interactive"), page_id: @page.public_id))
      assert_equal "This session did not open that review", call(ReviewComplete, interactive, page_id: @page.public_id)[:stderr]

      opener = @page.open_review.session
      assert_match(/verdict must be one of/, call(ReviewComplete, opener, page_id: @page.public_id, verdict: "great")[:stderr])
      assert @page.open_review.open?
    end
  end
end
