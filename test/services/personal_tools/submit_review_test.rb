# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class SubmitReviewTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company, name: "Dana Kim")
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
      board = create(:board, project: @project)
      @task = create(:board_task, board: board, board_column: create(:board_column, board: board))
      @page = create(:page, :published, project: @project)
      @gate = Gate.create!(board_task: @task, gate_type: "review", creator: @user)
      @review = create(:page_review, :gated, page: @page, board_task: @task, gate: @gate)
    end

    def submit(user: @user, **params)
      SubmitReview.new(params: { project_id: @project.id, review_id: @review.id, **params }, user: user).execute
    end

    test "a member's verdict through their own agent is recorded under their name and closes a gated review" do
      result = submit(verdict: "looks_good", note: "Ship it",
                      notes: [ { label: "change", text: "Bigger title", flow_id: "title", quote: "Plan" } ])

      assert_equal 0, result[:exit_code], result[:stderr]
      submission = @review.submissions.last
      assert_equal [ "Dana Kim", true, "mcp", "Ship it" ],
                   [ submission.reviewer_name, submission.verified?, submission.via.to_s, submission.note ]
      assert_equal [ { "label" => "change", "text" => "Bigger title", "anchor" => { "flow_id" => "title", "quote" => "Plan" } } ],
                   submission.notes
      assert_equal [ "completed", "approved" ], [ @review.reload.state, @review.verdict ]
      assert @gate.reload.resolved?
      assert_equal "completed", JSON.parse(result[:stdout]).dig("review", "state")
    end

    test "feedback on an interactive review says whether it is on its way to the session that asked" do
      @review.update!(state: "completed")
      session = create(:terminal_session, :agent_session, user: @user, project: @project, mode: "interactive", state: "ready")
      @review = create(:page_review, page: @page, session: session)

      assert_equal "waiting", JSON.parse(submit(notes: [ { label: "question", text: "Why Q3?" } ])[:stdout])["delivery"]

      session.update_column(:state, "finished")
      assert_equal "undeliverable", JSON.parse(submit(note: "And the outro")[:stdout])["delivery"]
    end

    test "notes without a verdict leave the review open" do
      submit(notes: [ { label: "question", text: "Why Q3?" } ])

      assert @review.reload.open?
      assert_equal 1, @review.submissions.last.page_version
      assert @gate.reload.pending?
    end

    test "a verdict names its version once a newer one is out, and confirms an older one" do
      create(:page_version, page: @page, number: 2)
      @page.update!(latest_version: 2)

      assert_match(/Say which version .* pass page_version/, submit(verdict: "looks_good")[:stderr])
      assert_match(/about version 1.* confirm_older_version: true/, submit(verdict: "looks_good", page_version: 1)[:stderr])
      assert @review.reload.open?
      assert_empty @review.submissions

      review = JSON.parse(submit(verdict: "looks_good", page_version: 1, confirm_older_version: true)[:stdout])["review"]
      assert_equal [ "completed", 1, 2 ], review.values_at("state", "version", "latest_version")
      assert_equal 1, @review.submissions.last.page_version
    end

    test "an invalid note or a closed review comes back as an error" do
      assert_match(/each note needs a label/, submit(notes: [ { label: "change" } ])[:stderr])

      @review.update!(state: "completed")
      assert_equal "This review is closed", submit(verdict: "looks_good")[:stderr]
    end

    test "a viewer may not submit, and a review of another project is not found" do
      viewer = create(:user, :viewer, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com")
      @project.add_collaborator(viewer)
      assert_raises(Base::UnauthorizedError) { submit(user: viewer, verdict: "looks_good") }

      foreign = create(:page_review, page: create(:page, :published))
      assert_raises(Base::NotFoundError) { submit(review_id: foreign.id) }
      assert @review.reload.open?
    end
  end
end
