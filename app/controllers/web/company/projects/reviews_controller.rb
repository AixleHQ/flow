# frozen_string_literal: true

# Reviews in Flow (docs/design/interactive-pages.md §6.9): a member's review, signed in under
# their own name. A review is a state of its page, so its screen is the page's: the
# addresses reviews had of their own lead there.
class Web::Company::Projects::ReviewsController < Web::Company::Projects::ApplicationController
  def index
    redirect_to company_project_pages_path(current_project, tab: "needs-review")
  end

  def show
    redirect_to page_path(load_review)
  end

  def submit
    review = load_review
    notes = Array(params[:notes]).map { |note| PageNote.normalize(note) }
    submission = Pages::Reviews.submit!(review: review, reviewer_name: current_user.name, user: current_user,
                                        verdict: params[:verdict].to_s.presence_in(%w[looks_good needs_changes none]) || "none",
                                        note: params[:note], notes: notes, via: "flow", page_version: params[:page_version],
                                        confirm_older: confirm_older?)
    redirect_back fallback_location: page_path(review), notice: submitted_notice(submission)
  rescue ActiveRecord::RecordInvalid, Pages::Reviews::Refused => e
    redirect_back fallback_location: page_path(review), alert: e.message
  end

  def accept
    review = load_review
    submission = review.submissions.find(params[:submission_id])
    Pages::Reviews.accept!(review: review, submission: submission, user: current_user, confirm_older: confirm_older?)
    redirect_back fallback_location: page_path(review), notice: "Verdict accepted"
  rescue Pages::Reviews::Refused => e
    redirect_back fallback_location: page_path(review), alert: e.message
  end

  # A closed review can be opened again (§6.9): a new review of the same page.
  def reopen
    review = load_review
    return redirect_back(fallback_location: page_path(review), alert: "This review is open") if review.open?

    session = review.session || review.page.author_session
    session = Pages::Delivery.reachable(session) if review.interactive?
    unless session
      return redirect_back(fallback_location: page_path(review),
                           alert: "The session that opened this review is gone; a new one opens the next review")
    end

    route = { on_pass_column: review.gate&.on_pass_column, on_fail_column: review.gate&.on_fail_column }.compact
    reopened = Pages::Reviews.open!(page: review.page, session: session, note: review.note, route: route)
    redirect_to page_path(reopened), notice: "Review opened again"
  rescue Pages::Reviews::Refused => e
    redirect_back fallback_location: page_path(review), alert: e.message
  end

  private

  def confirm_older?
    ActiveModel::Type::Boolean.new.cast(params[:confirm_older_version]) || false
  end

  def submitted_notice(submission)
    case submission.delivery_state
    when "waiting" then "Review submitted. It goes to the session that asked."
    when "undeliverable" then "Review saved, but the session that asked has ended: no agent gets it."
    else "Review submitted"
    end
  end

  def load_review
    PageReview.where(project: current_project).find(params[:id])
  end

  # A closed review opens on the version it was about, where its notes point.
  def page_path(review)
    earlier = review.page_version if !review.open? && review.page_version < review.page.latest_version
    company_project_page_path(current_project, review.page, { review: review.id, v: earlier }.compact)
  end
end
