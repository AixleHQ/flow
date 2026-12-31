# frozen_string_literal: true

module Pages
  # Reviews: a page open for feedback (docs/design/interactive-pages.md §6.9).
  #
  # An interactive session gets the feedback as it comes; the first verdict on it closes
  # the review, whoever gives it, a visitor included, and so does its person. An automatic
  # step leaves its board task waiting on a review gate; the first member's verdict closes
  # the review and resolves the gate, which moves the task to the column the review names
  # for that verdict or fires its column's workflow again (Gates::Route). There a visitor's
  # verdict is feedback until a member accepts it, since it would move the task. Anyone
  # writing in the page's chat can have its page agent close the review, gated or not.
  #
  # The page may get a new version meanwhile. A verdict on an older one closes the review
  # only when whoever gives it confirms that (`confirm_older`), on every path above.
  module Reviews
    class Refused < StandardError; end
    class OlderVersion < Refused; end

    VERDICT_FOR = { "looks_good" => "approved", "needs_changes" => "changes_requested" }.freeze

    module_function

    # `route` is where the board task goes when the review is approved or not:
    # `{ on_pass_column:, on_fail_column: }` (Gates::Route).
    def open!(page:, session:, note: nil, route: {})
      raise Refused, "The page has no published version to review" if page.latest_version.zero?
      raise Refused, "A review of this page is already open" if page.open_review

      step_run = session.step_run
      run = step_run&.workflow_run
      task = run&.board_task
      mode = session.mode.to_s == "interactive" ? "interactive" : "gated"
      review = PageReview.transaction do
        if mode == "gated" && task
          metadata = { "page_id" => page.id }
          metadata["draft_test"] = true if run.workflow&.draft?
          gate = Gate.create!(board_task: task, gate_type: "review", creator: run.user, metadata: metadata, **route)
        end
        PageReview.create!(page: page, project: page.project, session: session, step_run: step_run, workflow_run: run,
                           board_task: task, gate: gate, requested_by: session.user, note: note.to_s.strip.presence,
                           mode: mode, page_version: page.latest_version)
      end
      activity(review, :review_requested, session.user, actor_type: :agent)
      Notifications.publish("review.requested", subject: review, project: review.project) if review.gated?
      Pages::Events.review(page)
      review
    rescue ActiveRecord::RecordNotUnique
      raise Refused, "A review of this page is already open"
    end

    # @param user [User, nil] a signed-in member, or nil for a visitor with the password
    # @param page_version [Integer, String, nil] the version the reviewer had open
    # @param confirm_older [Boolean] they know that version is not the latest
    def submit!(review:, reviewer_name:, verdict:, note:, notes:, via:, user: nil, page_version: nil, confirm_older: false)
      raise Refused, "This review is closed" unless review.open?

      closes = closes?(review, user, verdict)
      version = reviewed_version(review, page_version)
      check_version!(review, version, confirm_older) if closes
      submission = review.submissions.create!(
        user: user, reviewer_name: (user&.name.presence || reviewer_name.to_s.strip).truncate(80),
        verified: user.present?, verdict: verdict.presence || "none", note: note.to_s.strip.presence,
        notes: Array(notes).map { |n| n.respond_to?(:to_unsafe_h) ? n.to_unsafe_h : n.to_h }.map(&:deep_stringify_keys),
        via: via, page_version: version || review.page.latest_version
      )
      activity(review, :review_submitted, user, actor_type: user ? :human : :system,
               extra: { "reviewer_name" => submission.reviewer_name, "verified" => submission.verified?,
                        "verdict" => submission.verdict.to_s })
      Notifications.publish("review.feedback", subject: review, project: review.project, actor: user,
                                               submission_id: submission.id, reviewer_name: submission.reviewer_name,
                                               verified: submission.verified?, verdict: submission.verdict.to_s)
      if closes
        complete!(review: review, user: user, verdict: VERDICT_FOR.fetch(submission.verdict.to_s),
                  name: (submission.reviewer_name unless user), page_version: submission.page_version)
      end
      Pages::DeliveryJob.kick("review", review.id) if review.reload.interactive?
      Pages::Events.review(review.page)
      submission
    end

    # A member takes a visitor's verdict as their own: it closes the review as their verdict
    # would, recorded as given by them, on the version the visitor reviewed, and naming whose
    # verdict it was.
    def accept!(review:, submission:, user:, confirm_older: false)
      raise Refused, "A verdict on a review an interactive session opened closes it as it is" unless review.gated?
      raise Refused, "That feedback gives no verdict to accept" unless submission.verdict.to_s.in?(VERDICT_FOR.keys)
      raise Refused, "Only a member of the project accepts a verdict" unless member?(review, user)

      submit!(review: review, reviewer_name: user.name, user: user, verdict: submission.verdict.to_s,
              note: "Accepted the verdict of #{submission.reviewer_name}#{' (unverified)' unless submission.verified?}.",
              notes: [], via: "flow", page_version: submission.page_version || review.page_version,
              confirm_older: confirm_older)
    end

    # Closes the review: by the interactive session's person or by someone writing in the
    # page's chat (both through `review_complete`), by the first verdict on it (a
    # member's, on a gated one), or by Pages::Sweep once the interactive session that asked
    # has ended for good (`reason: "session_ended"`). `name` is who closed it when they
    # have no account: a visitor on the page or in the chat.
    def close!(review:, user:, verdict: nil, name: nil, reason: nil, page_version: nil, confirm_older: false)
      version = reviewed_version(review, page_version)
      check_version!(review, version, confirm_older) if verdict.present?
      complete!(review: review, user: user, verdict: verdict, name: name, reason: reason, page_version: version)
    end

    def complete!(review:, user:, verdict:, name:, page_version:, reason: nil)
      closed = PageReview.transaction do
        review.lock!
        next false unless review.open?

        review.update!(state: "completed", verdict: verdict.presence, closed_by: user,
                       closed_by_name: (name.to_s.strip.truncate(80).presence unless user), closed_at: Time.current,
                       closed_reason: reason)
        true
      end
      return review unless closed

      resolve_gate(review, page_version)
      Notifications.resolve("review.requested", subject: review, by: user || review.closer_name,
                                                resolution: review.verdict&.to_s)
      activity(review, :review_completed, user, extra: { "verdict" => review.verdict.to_s, "closed_by" => review.closer_name,
                                                         "closed_reason" => review.closed_reason&.to_s }.compact)
      Pages::Events.review(review.page)
      review
    end

    # A page can get a new version while its review is open, so the version a reviewer
    # had open is theirs to say. Nil when they do not say (an agent through MCP) and the
    # page has a newer version than the one the review opened on: it can be either.
    def reviewed_version(review, page_version)
      latest = review.page.latest_version
      version = Integer(page_version, exception: false)
      return version if version&.between?(1, latest)

      latest if latest == review.page_version
    end

    def check_version!(review, version, confirmed)
      latest = review.page.latest_version
      if version.nil?
        raise OlderVersion, "Version #{latest} of this page came out after the review opened on version " \
                            "#{review.page_version}. Say which version the verdict is about."
      end
      return if version == latest || confirmed

      raise OlderVersion, "Version #{latest} of this page is out, and the verdict is about version #{version}. " \
                          "Look at version #{latest}, or confirm the verdict for version #{version}."
    end

    def closes?(review, user, verdict)
      verdict.to_s.in?(VERDICT_FOR.keys) && (review.interactive? || member?(review, user))
    end

    def member?(review, user)
      user.present? && review.project.accessible_by?(user)
    end

    def resolve_gate(review, page_version)
      gate = review.gate
      return unless gate&.pending?

      TaskService.resolve_gate(gate: gate, resolution_data: {
        "outcome" => review.verdict.to_s, "conclusion" => review.verdict.to_s, "page_id" => review.page_id,
        "review_id" => review.id, "page_version" => page_version, "closed_by" => review.closer_name
      }.compact)
    end

    def activity(review, event, actor, actor_type: :human, extra: {})
      task = review.board_task
      return unless task

      BoardActivity.create!(project: task.project, board_task: task, event_type: event, actor: actor || review.requested_by,
                            actor_type: actor_type,
                            metadata: { "page_title" => review.page.title, "page_id" => review.page.public_id,
                                        "review_id" => review.id }.merge(extra))
      BoardRefresh.request_columns(task.board_column_id)
    rescue StandardError => e
      Rails.logger.warn("[Pages::Reviews] activity #{event} not recorded: #{e.message}")
    end

    # Checks no version: submit! and close! do.
    private_class_method :complete!
  end
end
