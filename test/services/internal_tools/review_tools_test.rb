# frozen_string_literal: true

require "test_helper"

module InternalTools
  class ReviewToolsTest < ActiveSupport::TestCase
    setup do
      @company = create(:company)
      @owner = create(:user, company: @company, name: "Dana Kim")
      @project = create(:project, company: @company, owner: @owner)
      @board = create(:board, project: @project)
      @task = create(:board_task, board: @board, board_column: create(:board_column, board: @board))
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
      assert_equal [ "gated", true, @page.url, FlowLinks.review(review), FlowLinks.page(@page) ],
                   data.values_at("mode", "gate", "url", "review_url", "flow_url")
      assert_equal [ "Check Q3", @task ], [ review.note, review.gate.board_task ]
    end

    test "request_review puts the columns named in on_pass and on_fail on the review gate" do
      design = create(:board_column, board: @board, name: "Design")

      data = payload(call(RequestReview, step_session("non_interactive"), page_id: @page.public_id,
                                                                          on_pass: "Design", on_fail: @task.board_column.name))

      gate = PageReview.find(data["review_id"]).gate
      assert_equal [ design, @task.board_column ], [ gate.on_pass_column, gate.on_fail_column ]
    end

    test "request_review refuses a column its task's project does not have, and opens nothing" do
      result = call(RequestReview, step_session("non_interactive"), page_id: @page.public_id, on_pass: "Shipped")

      assert_equal "on_pass: no column 'Shipped' in this project. Columns: #{@task.board_column.name}", result[:stderr]
      assert_equal 0, PageReview.count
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

    test "an interactive session that can open a review is given review_complete; an automatic one is not" do
      Tools::Reconciler.run!
      interactive, automatic, bare = step_session("interactive"), step_session("non_interactive"), step_session("interactive")
      [ interactive, automatic ].each { |session| session.tools << Tool.shadow_rows_for_names(%w[request_review]) }

      assert_includes interactive.available_tools.map(&:name), "review_complete"
      assert_not_includes automatic.available_tools.map(&:name), "review_complete"
      assert_not_includes bare.available_tools.map(&:name), "review_complete"
    end

    test "review_complete closes the review this interactive session opened, as its owner, with the verdict given" do
      session = step_session("interactive")
      review_id = payload(call(RequestReview, session, page_id: @page.public_id))["review_id"]

      data = payload(call(ReviewComplete, session, page_id: @page.public_id, verdict: "approved"))

      review = PageReview.find(review_id)
      assert_equal({ "page_id" => @page.public_id, "review_id" => review_id, "state" => "completed", "verdict" => "approved" }, data)
      assert_equal [ "completed", "approved", @owner ], [ review.state, review.verdict, review.closed_by ]
    end

    def publish_version(number)
      create(:page_version, page: @page, number: number)
      @page.update!(latest_version: number)
    end

    test "review_complete wants the version of a verdict once the page has a newer one, and a word for an older one" do
      session = step_session("interactive")
      payload(call(RequestReview, session, page_id: @page.public_id))
      publish_version(2)

      asked = call(ReviewComplete, session, page_id: @page.public_id, verdict: "approved")
      assert_match(/Say which version .* pass page_version/, asked[:stderr])
      older = call(ReviewComplete, session, page_id: @page.public_id, verdict: "approved", page_version: 1)
      assert_match(/about version 1.* confirm_older_version: true/, older[:stderr])
      assert @page.open_review.open?

      payload(call(ReviewComplete, session, page_id: @page.public_id, verdict: "approved", page_version: 2))
      assert_equal "approved", @page.reviews.last.verdict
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

    # == review_complete from a page's chat ==

    def page_agent(page = @page)
      create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: "interactive",
                                                          metadata: { "page_id" => page.id })
    end

    test "every page's agent is given review_complete, and no tool that opens a review" do
      names = page_agent.available_tools.map(&:name)

      assert_includes names, "review_complete"
      assert_not_includes names, "request_review"
    end

    test "a page's agent closes its page's review on the word of a member writing in the chat, and the gate opens" do
      payload(call(RequestReview, step_session("non_interactive"), page_id: @page.public_id))
      member = create(:user, company: @company, name: "Lee Park")
      message = create(:page_message, page: @page, role: "member", user: member, author_name: "Lee Park")

      payload(call(ReviewComplete, page_agent, page_id: @page.public_id, verdict: "approved", message: message.n))

      review = @page.reviews.last
      assert_equal [ "completed", "approved", member ], [ review.state, review.verdict, review.closed_by ]
      gate = review.gate.reload
      assert gate.resolved?
      assert_equal "Lee Park", gate.resolution_data["closed_by"]
    end

    test "a verdict in the chat is about the version its writer had open, whatever the agent says" do
      payload(call(RequestReview, step_session("non_interactive"), page_id: @page.public_id))
      message = create(:page_message, page: @page, role: "member", user: @owner, author_name: "Dana Kim", canvas_version: 1)
      publish_version(2)
      close = { page_id: @page.public_id, verdict: "approved", message: message.n, page_version: 2 }

      assert_match(/about version 1/, call(ReviewComplete, page_agent, **close)[:stderr])
      assert @page.open_review.open?

      payload(call(ReviewComplete, page_agent, **close, confirm_older_version: true))
      assert_equal 1, @page.reviews.last.gate.reload.resolution_data["page_version"]
    end

    test "a visitor's word closes it too, recorded under the name they gave" do
      payload(call(RequestReview, step_session("interactive"), page_id: @page.public_id))
      message = create(:page_message, page: @page, role: "visitor", author_name: "Pat")

      payload(call(ReviewComplete, page_agent, page_id: @page.public_id, message: message.n))

      review = @page.reviews.last
      assert review.completed?
      assert_equal [ nil, "Pat (unverified)" ], [ review.closed_by, review.closer_name ]
    end

    test "a message the canvas sent, or one from before the review opened, closes nothing" do
      earlier = create(:page_message, page: @page, author_name: "Pat")
      travel 1.minute
      payload(call(RequestReview, step_session("interactive"), page_id: @page.public_id))
      member = create(:user, company: @company, name: "Lee Park")
      from_canvas = create(:page_message, page: @page, role: "member", user: member, author_name: "Lee Park", via: "canvas")

      [ earlier, from_canvas ].each do |message|
        assert_equal "Pass the number of the chat message that asked to close the review",
                     call(ReviewComplete, page_agent, page_id: @page.public_id, verdict: "approved", message: message.n)[:stderr]
      end
      assert @page.open_review.open?
    end

    test "a page's agent needs a person's message, and closes only its own page's review" do
      payload(call(RequestReview, step_session("interactive"), page_id: @page.public_id))
      reply = create(:page_message, :agent, page: @page)
      asked = create(:page_message, page: @page, author_name: "Pat")

      [ {}, { message: reply.n }, { message: asked.n + 1 } ].each do |extra|
        assert_equal "Pass the number of the chat message that asked to close the review",
                     call(ReviewComplete, page_agent, page_id: @page.public_id, **extra)[:stderr]
      end
      other_agent = page_agent(create(:page, :published, project: @project))
      assert_equal "A page's agent closes only its own page's review",
                   call(ReviewComplete, other_agent, page_id: @page.public_id, message: asked.n)[:stderr]
      assert @page.open_review.open?
    end
  end
end
