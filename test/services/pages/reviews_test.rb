# frozen_string_literal: true

require "test_helper"

module Pages
  class ReviewsTest < ActiveSupport::TestCase
    include ActiveJob::TestHelper

    setup do
      @company = create(:company)
      @owner = create(:user, company: @company, name: "Dana Kim")
      @project = create(:project, company: @company, owner: @owner)
      @board = create(:board, project: @project)
      @task = create(:board_task, board_column: create(:board_column, board: @board))
      @workflow = create(:workflow, scope: @project)
      @step = create(:step, workflow: @workflow)
      @page = create(:page, :published, project: @project, title: "Launch plan")
    end

    def session_for(mode, task: @task)
      run = create(:workflow_run, workflow: @workflow, project: @project, user: @owner, board_task: task)
      step_run = create(:step_run, workflow_run: run, step: @step)
      session = create(:terminal_session, :agent_session, :running, user: @owner, project: @project, mode: mode,
                                                                    initial_prompt: "go")
      step_run.update!(terminal_session: session)
      session.reload
    end

    def gated_review
      Reviews.open!(page: @page, session: session_for("non_interactive"))
    end

    def submit(review, user: nil, verdict: "none", name: "Pat", notes: [], **version)
      Reviews.submit!(review: review, reviewer_name: name, verdict: verdict, note: nil, notes: notes, via: "page",
                      user: user, **version)
    end

    def publish_version(number)
      create(:page_version, page: @page, number: number)
      @page.update!(latest_version: number)
    end

    test "an automatic step on a board task opens a gated review and puts a review gate on the task" do
      review = Reviews.open!(page: @page, session: session_for("non_interactive"), note: "  Check the numbers ")

      assert review.gated?
      assert review.open?
      assert_equal [ "Check the numbers", 1, @task ], [ review.note, review.page_version, review.board_task ]
      gate = review.gate
      assert gate.review?
      assert gate.pending?
      assert_equal [ @task, @owner, @page.id ], [ gate.board_task, gate.creator, gate.metadata["page_id"] ]
      activity = BoardActivity.find_by!(board_task: @task, event_type: "review_requested")
      assert_equal "agent", activity.actor_type
      assert_equal({ "page_title" => "Launch plan", "page_id" => @page.public_id, "review_id" => review.id }, activity.metadata)
    end

    test "an interactive session's review, and an automatic run's without a task, put no gate on anything" do
      interactive = Reviews.open!(page: @page, session: session_for("interactive"))
      assert interactive.interactive?
      assert_nil interactive.gate
      Reviews.close!(review: interactive, user: @owner)

      taskless = Reviews.open!(page: @page, session: session_for("non_interactive", task: nil))
      assert taskless.gated?
      assert_nil taskless.gate
      assert_equal 0, Gate.count
    end

    test "a page with nothing published, or with a review already open, is refused" do
      unpublished = create(:page, project: @project)
      error = assert_raises(Reviews::Refused) { Reviews.open!(page: unpublished, session: session_for("interactive")) }
      assert_match(/no published version/, error.message)

      gated_review
      error = assert_raises(Reviews::Refused) { Reviews.open!(page: @page, session: session_for("interactive")) }
      assert_match(/already open/, error.message)
    end

    test "a member's verdict closes a gated review and resolves its gate with that verdict" do
      review = gated_review
      member = create(:user, company: @company, name: "Lee Park")
      @project.add_collaborator(member)

      submission = submit(review, user: member, verdict: "looks_good", name: "Someone else",
                                  notes: [ { label: "like", anchor: { selector: "h1" } } ])

      assert_equal [ "Lee Park", true ], [ submission.reviewer_name, submission.verified? ]
      assert_equal [ { "label" => "like", "anchor" => { "selector" => "h1" } } ], submission.notes
      review.reload
      assert review.completed?
      assert_equal [ "approved", member ], [ review.verdict, review.closed_by ]
      assert_not_nil review.closed_at
      gate = review.gate.reload
      assert gate.resolved?
      assert_equal({ "outcome" => "approved", "conclusion" => "approved", "page_id" => @page.id,
                     "review_id" => review.id, "page_version" => 1, "closed_by" => "Lee Park" }, gate.resolution_data)
      assert gate.passed?
      assert_equal %w[review_requested review_submitted review_completed],
                   BoardActivity.where(board_task: @task).order(:id).pluck(:event_type)
    end

    test "needs changes closes a gated review as changes requested" do
      review = gated_review

      submit(review, user: @owner, verdict: "needs_changes")

      assert_equal "changes_requested", review.reload.verdict
      assert_equal "changes_requested", review.gate.reload.resolution_data["outcome"]
    end

    test "an approved review takes the task to its on_pass column; changes requested run the column again" do
      column = @task.board_column
      own = create(:workflow, scope: @project)
      ColumnWorkflowBinding.create!(board_column: column, workflow: own, trigger_mode: :auto, cooldown_seconds: 0)
      design = create(:board_column, board: @board, name: "Design")
      design_workflow = create(:workflow, scope: @project)
      ColumnWorkflowBinding.create!(board_column: design, workflow: design_workflow, trigger_mode: :auto,
                                    cooldown_seconds: 0)

      WorkflowService.expects(:enqueue).with(has_entries(workflow: own, task: @task)).once
      WorkflowService.expects(:enqueue).with(has_entries(workflow: design_workflow, task: @task)).once

      first = Reviews.open!(page: @page, session: session_for("non_interactive"), route: { on_pass_column: design })
      assert_equal design, first.gate.on_pass_column
      submit(first, user: @owner, verdict: "needs_changes")
      assert_equal column, @task.reload.board_column

      second = Reviews.open!(page: @page, session: session_for("non_interactive"), route: { on_pass_column: design })
      submit(second, user: @owner, verdict: "looks_good")
      assert_equal design, @task.reload.board_column
    end

    test "a gated review closed without a verdict sends the task nowhere, whatever its gate names" do
      column = @task.board_column
      own = create(:workflow, scope: @project)
      ColumnWorkflowBinding.create!(board_column: column, workflow: own, trigger_mode: :auto, cooldown_seconds: 0)
      elsewhere = create(:board_column, board: @board)
      review = Reviews.open!(page: @page, session: session_for("non_interactive"),
                             route: { on_pass_column: elsewhere, on_fail_column: elsewhere })

      WorkflowService.expects(:enqueue).with(has_entries(workflow: own, task: @task)).once

      Reviews.close!(review: review, user: nil, name: "Visitor")

      assert_equal column, @task.reload.board_column
    end

    test "a visitor's verdict, a member's notes alone and an outsider's verdict leave a gated review open" do
      review = gated_review
      outsider = create(:user, company: create(:company))

      visitor = submit(review, verdict: "looks_good", name: "  Pat  ")
      submit(review, user: @owner, verdict: "none", notes: [ { label: "question", text: "Why Q3?" } ])
      submit(review, user: outsider, verdict: "looks_good")

      assert review.reload.open?
      assert review.gate.reload.pending?
      assert_equal [ "Pat", false ], [ visitor.reviewer_name, visitor.verified? ]
      submitted = BoardActivity.where(board_task: @task, event_type: "review_submitted").order(:id).first
      assert_equal [ "system", "Pat", false, "looks_good" ],
                   [ submitted.actor_type, *submitted.metadata.values_at("reviewer_name", "verified", "verdict") ]
    end

    test "a member accepting a visitor's verdict closes a gated review with it, recorded as theirs" do
      review = gated_review
      visitor = submit(review, verdict: "needs_changes", name: "Pat")

      accepted = Reviews.accept!(review: review, submission: visitor, user: @owner)

      assert_equal [ "Dana Kim", true, "needs_changes", "Accepted the verdict of Pat (unverified)." ],
                   [ accepted.reviewer_name, accepted.verified?, accepted.verdict.to_s, accepted.note ]
      assert_equal [ "completed", "changes_requested", @owner ], [ review.reload.state, review.verdict, review.closed_by ]
      assert review.gate.reload.resolved?
    end

    test "accepting is refused for feedback without a verdict, an outsider, an interactive review and a closed one" do
      review = gated_review
      outsider = create(:user, company: create(:company))
      no_verdict = submit(review, notes: [ { label: "question", text: "Why Q3?" } ])
      verdict = submit(review, verdict: "looks_good")

      assert_match(/no verdict/, assert_raises(Reviews::Refused) { Reviews.accept!(review: review, submission: no_verdict, user: @owner) }.message)
      assert_match(/member/, assert_raises(Reviews::Refused) { Reviews.accept!(review: review, submission: verdict, user: outsider) }.message)
      assert review.reload.open?

      Reviews.close!(review: review, user: @owner)
      assert_match(/closed/, assert_raises(Reviews::Refused) { Reviews.accept!(review: review, submission: verdict, user: @owner) }.message)

      interactive = Reviews.open!(page: @page, session: session_for("interactive"))
      visitor = submit(interactive, notes: [ { label: "like", text: "Nice" } ])
      assert_match(/interactive/, assert_raises(Reviews::Refused) { Reviews.accept!(review: interactive, submission: visitor, user: @owner) }.message)
    end

    test "notes on an interactive review are sent on to its session and leave it open" do
      review = Reviews.open!(page: @page, session: session_for("interactive"))

      assert_enqueued_with(job: Pages::DeliveryJob, args: [ "review", review.id, 0 ]) do
        submit(review, notes: [ { label: "question", text: "Why Q3?" } ])
      end
      assert review.reload.open?
    end

    test "the first verdict on an interactive review closes it, a visitor's too, and still reaches its session" do
      review = Reviews.open!(page: @page, session: session_for("interactive"))

      assert_enqueued_with(job: Pages::DeliveryJob, args: [ "review", review.id, 0 ]) do
        submit(review, name: "Pat", verdict: "needs_changes")
      end

      review.reload
      assert_equal [ "completed", "changes_requested", "Pat (unverified)" ], [ review.state, review.verdict, review.closer_name ]
      member = Reviews.open!(page: @page, session: session_for("interactive"))
      submit(member, user: @owner, verdict: "looks_good")
      assert_equal [ "approved", "Dana Kim" ], [ member.reload.verdict, member.closer_name ]
    end

    test "a submission records the page version its reviewer had open, the live one when they do not say" do
      review = Reviews.open!(page: @page, session: session_for("interactive"))
      publish_version(2)

      on_v1 = Reviews.submit!(review: review, reviewer_name: "Pat", verdict: "none", note: "v1 notes", notes: [],
                              via: "page", page_version: "1")
      unsaid = Reviews.submit!(review: review, reviewer_name: "Pat", verdict: "none", note: "later", notes: [],
                               via: "mcp")
      unknown = Reviews.submit!(review: review, reviewer_name: "Pat", verdict: "none", note: "bad", notes: [],
                                via: "page", page_version: 9)

      assert_equal [ 1, 2, 2 ], [ on_v1, unsaid, unknown ].map(&:page_version)
      assert_equal 1, review.reload.page_version
    end

    test "a verdict on an older version closes a review only when it is confirmed, and leaves nothing otherwise" do
      { "non_interactive" => @owner, "interactive" => nil }.each do |mode, reviewer|
        review = Reviews.open!(page: @page, session: session_for(mode))
        reviewed = review.page_version
        publish_version(reviewed + 1)

        error = assert_raises(Reviews::OlderVersion) do
          submit(review, user: reviewer, verdict: "looks_good", page_version: reviewed)
        end
        assert_match(/Version #{reviewed + 1} of this page is out, and the verdict is about version #{reviewed}/, error.message)
        assert review.reload.open?
        assert_empty review.submissions

        submission = submit(review, user: reviewer, verdict: "looks_good", page_version: reviewed, confirm_older: true)
        assert_equal reviewed, submission.page_version
        assert_equal [ "completed", "approved" ], [ review.reload.state, review.verdict ]
      end
    end

    test "the gate keeps the version the verdict was about" do
      review = gated_review
      publish_version(2)

      submit(review, user: @owner, verdict: "needs_changes", page_version: 1, confirm_older: true)

      assert_equal 1, review.gate.reload.resolution_data["page_version"]
    end

    test "a verdict on the latest version needs no confirmation, whichever version the review opened on" do
      review = gated_review
      publish_version(2)

      submit(review, user: @owner, verdict: "looks_good", page_version: 2)

      assert_equal [ "completed", 2 ], [ review.reload.state, review.gate.reload.resolution_data["page_version"] ]
    end

    test "a verdict that names no version is refused once a newer one is out, even when confirmed" do
      review = gated_review
      publish_version(2)

      error = assert_raises(Reviews::OlderVersion) { submit(review, user: @owner, verdict: "looks_good", confirm_older: true) }

      assert_match(/Say which version/, error.message)
      assert review.reload.open?
    end

    test "feedback that closes nothing is taken on an older version as it is" do
      review = gated_review
      publish_version(2)

      visitor = submit(review, verdict: "looks_good", page_version: 1)
      notes = submit(review, user: @owner, notes: [ { label: "question", text: "Why Q3?" } ], page_version: 1)

      assert_equal [ 1, 1 ], [ visitor.page_version, notes.page_version ]
      assert review.reload.open?
    end

    test "an accepted verdict keeps the version its author reviewed, and an older one has to be confirmed" do
      review = gated_review
      visitor = submit(review, verdict: "looks_good", page_version: 1)
      publish_version(2)
      review.reload

      assert_raises(Reviews::OlderVersion) { Reviews.accept!(review: review, submission: visitor, user: @owner) }
      assert review.reload.open?

      accepted = Reviews.accept!(review: review, submission: visitor, user: @owner, confirm_older: true)
      assert_equal 1, accepted.page_version
      assert_equal [ "completed", 1 ], [ review.reload.state, review.gate.reload.resolution_data["page_version"] ]
    end

    test "closing with a verdict on an older version needs the same confirmation; without one it needs none" do
      review = gated_review
      publish_version(2)

      assert_raises(Reviews::OlderVersion) { Reviews.close!(review: review, user: @owner, verdict: "approved") }
      assert_raises(Reviews::OlderVersion) { Reviews.close!(review: review, user: @owner, verdict: "approved", page_version: 1) }
      assert review.reload.open?

      Reviews.close!(review: review, user: @owner)
      assert review.reload.completed?
    end

    test "a closed review takes no more feedback" do
      review = gated_review
      Reviews.close!(review: review, user: @owner, verdict: "approved")

      error = assert_raises(Reviews::Refused) { submit(review, user: @owner, verdict: "looks_good") }
      assert_match(/closed/, error.message)
    end

    test "closing is done once: a second close changes nothing and records nothing" do
      review = Reviews.open!(page: @page, session: session_for("interactive"))

      Reviews.close!(review: review, user: @owner, verdict: "approved")
      closed_at = review.reload.closed_at
      Reviews.close!(review: review, user: create(:user, company: @company), verdict: "changes_requested")

      review.reload
      assert_equal [ "approved", @owner, closed_at ], [ review.verdict, review.closed_by, review.closed_at ]
      assert_equal 1, BoardActivity.where(board_task: @task, event_type: "review_completed").count
    end
  end
end
