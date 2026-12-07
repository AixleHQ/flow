# frozen_string_literal: true

module Notifications
  module Kinds
    # Reviews of pages (docs/design/interactive-pages.md §6.9).
    module Reviews
      def self.review_params(review)
        run = review.workflow_run
        task = review.board_task
        { review_id: review.id, page_title: review.page.title, project_name: review.project.name,
          task_number: task&.number, task_title: task&.title,
          workflow_name: run&.workflow&.name, step_name: review.step_run&.step&.name }
      end

      module Rendering
        private

        def review_path(notification)
          review_id = param(notification, :review_id)
          return nil unless notification.project_id && review_id

          company_project_review_path(notification.project_id, review_id, company_slug: company_slug(notification))
        end

        def page_label(notification) = param(notification, :page_title)
      end

      # A gated review holds its card on the review gate until a member gives a verdict, so it
      # passes a project mute like a step waiting for a decision.
      class Requested < Kind
        include Rendering

        kind "review.requested", category: :needs_action, actionable: true, passes_mute: true,
                                 label: "A page waits for your review",
                                 description: "An automatic step opened a review of a page and its task waits until " \
                                              "a member gives a verdict.",
                                 tone: :action, icon: :clipboard_check

        VERBS = { "approved" => " was approved", "changes_requested" => ": changes requested" }.freeze

        def recipient_ids(event)
          review = event.subject
          ids = review.board_task ? Tasks.assignee_ids(review.board_task) : []
          ids + [ review.workflow_run&.user_id ]
        end

        def relevant?(event) = event.subject.gated? && event.subject.open?
        def group_key(event) = "review:#{event.subject.id}"
        def params(event) = Reviews.review_params(event.subject)

        def title(notification)
          page = strong(page_label(notification))
          task = (strong(task_label(notification)) if param(notification, :task_number))
          return text("Review ", page, *([ " for ", task ] if task)) unless notification.resolved?

          head = text(page, *([ " for ", task ] if task))
          verb = VERBS[param(notification, :resolution)]
          return head + text(" no longer needs your review") unless verb

          by = param(notification, :resolved_by)
          head + text(verb, *([ " by ", strong(by) ] if by))
        end

        def meta(notification) = [ project_name(notification), param(notification, :workflow_name) ].compact
        def action_label(notification) = notification.resolved? ? nil : "Review"
        def target_path(notification) = review_path(notification)
      end

      # Visitors reviewing a page cannot be told anything, so the person who asked for the
      # review is told what came in.
      class Feedback < Kind
        include Rendering

        kind "review.feedback", category: :runs, label: "New feedback on a review you asked for",
                                description: "Someone reviewed a page your session or run opened for review.",
                                tone: :info, icon: :message

        VERDICTS = { "looks_good" => ": looks good", "needs_changes" => ": needs changes" }.freeze

        def recipient_ids(event) = [ event.subject.requested_by_id ]
        def relevant?(event) = PageReviewSubmission.exists?(id: event.data[:submission_id])
        def group_key(event) = "review.feedback:#{event.subject.id}"

        def params(event)
          Reviews.review_params(event.subject).merge(event.data.slice(:submission_id, :reviewer_name, :verified, :verdict))
        end

        def title(notification)
          page = strong(page_label(notification))
          return text(strong("#{notification.count} new reviews"), " on ", page) if notification.count > 1

          name = param(notification, :reviewer_name)
          name = "#{name} (unverified)" unless param(notification, :verified)
          text(strong(name), " reviewed ", page, VERDICTS[param(notification, :verdict)])
        end

        def quote(notification)
          PageReviewSubmission.find_by(id: param(notification, :submission_id))&.note.to_s.squish.truncate(200).presence
        end

        def meta(notification) = [ project_name(notification), "Reviews" ].compact
        def target_path(notification) = review_path(notification)
      end
    end
  end
end
