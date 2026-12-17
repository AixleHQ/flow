# frozen_string_literal: true

# Reviews in Flow (docs/design/interactive-pages.md §6.9): the project's Reviews screen and
# a review's screen, where a member reviews signed in under their own name. The page is
# framed from its canvas origin; the review panel is Flow's own footer, and the frame only
# proposes notes over postMessage.
class Web::Company::Projects::ReviewsController < Web::Company::Projects::ApplicationController
  def index
    reviews = PageReview.where(project: current_project).includes(:page, :requested_by, :closed_by, :board_task,
                                                                  :submissions, step_run: :step,
                                                                  gate: %i[on_pass_column on_fail_column])
                        .order(created_at: :desc).limit(200)
    reviewed = PageReviewSubmission.where(page_review_id: reviews.map(&:id), user_id: current_user.id).distinct.pluck(:page_review_id)
    render inertia: "Projects/Reviews/ReviewsPage", props: {
      reviews: reviews.map { |review| PageReviewResource.new(review).to_h.merge(reviewed_by_me: reviewed.include?(review.id)) }
    }
  end

  def show
    review = load_review
    read_notifications_about(review)
    page = review.page
    shown = page.served? && review.page_version.positive? ? page.versions.find_by(number: latest_number(page, review)) : nil
    render inertia: "Projects/Reviews/ReviewScreen", props: {
      review: PageReviewResource.new(review).to_h,
      submissions: review.submissions.map { |submission| PageReviewSubmissionResource.new(submission).to_h },
      earlier: page.reviews.where.not(id: review.id).includes(gate: %i[on_pass_column on_fail_column])
                   .order(created_at: :desc).limit(10).map { |r| PageReviewResource.new(r).to_h },
      canvas_url: page.served? && review.page_version.positive? ? Pages::Urls.canvas_url(page, latest_number(page, review)) : nil,
      canvas_version: page.served? && review.page_version.positive? ? latest_number(page, review) : nil,
      canvas_origin: Pages::Urls.canvas_origin(page),
      documents: shown ? Pages::Documents.props(page, shown) : [],
      page_id: page.id,
      can_close: review.gated? && review.open?,
      cable_stream: inertia_cable_stream(page)
    }
  end

  def submit
    review = load_review
    notes = Array(params[:notes]).map { |note| PageNote.normalize(note) }
    submission = Pages::Reviews.submit!(review: review, reviewer_name: current_user.name, user: current_user,
                                        verdict: params[:verdict].to_s.presence_in(%w[looks_good needs_changes none]) || "none",
                                        note: params[:note], notes: notes, via: "flow", page_version: params[:page_version])
    redirect_back fallback_location: company_project_review_path(current_project, review), notice: submitted_notice(submission)
  rescue ActiveRecord::RecordInvalid, Pages::Reviews::Refused => e
    redirect_back fallback_location: company_project_review_path(current_project, review), alert: e.message
  end

  def accept
    review = load_review
    submission = review.submissions.find(params[:submission_id])
    Pages::Reviews.accept!(review: review, submission: submission, user: current_user)
    redirect_back fallback_location: company_project_review_path(current_project, review), notice: "Verdict accepted"
  rescue Pages::Reviews::Refused => e
    redirect_back fallback_location: company_project_review_path(current_project, review), alert: e.message
  end

  # A closed review can be opened again (§6.9): a new review of the same page.
  def reopen
    review = load_review
    return redirect_back(fallback_location: company_project_reviews_path(current_project), alert: "This review is open") if review.open?

    session = review.session || review.page.author_session
    session = Pages::Delivery.reachable(session) if review.interactive?
    unless session
      return redirect_back(fallback_location: company_project_reviews_path(current_project),
                           alert: "The session that opened this review is gone; a new one opens the next review")
    end

    route = { on_pass_column: review.gate&.on_pass_column, on_fail_column: review.gate&.on_fail_column }.compact
    reopened = Pages::Reviews.open!(page: review.page, session: session, note: review.note, route: route)
    redirect_to company_project_review_path(current_project, reopened), notice: "Review opened again"
  rescue Pages::Reviews::Refused => e
    redirect_back fallback_location: company_project_reviews_path(current_project), alert: e.message
  end

  private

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

  def latest_number(page, review)
    review.open? ? page.latest_version : review.page_version
  end
end
