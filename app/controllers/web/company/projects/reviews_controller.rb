# frozen_string_literal: true

# Reviews in Flow (docs/design/interactive-pages.md §6.9): the project's Reviews screen and
# a review's screen, where a member reviews signed in under their own name. The page is
# framed from its canvas origin; the review panel is Flow's own footer, and the frame only
# proposes notes over postMessage.
class Web::Company::Projects::ReviewsController < Web::Company::Projects::ApplicationController
  def index
    reviews = PageReview.where(project: current_project).includes(:page, :requested_by, :closed_by, :board_task,
                                                                  :submissions, step_run: :step)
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
    render inertia: "Projects/Reviews/ReviewScreen", props: {
      review: PageReviewResource.new(review).to_h,
      submissions: review.submissions.map { |submission| PageReviewSubmissionResource.new(submission).to_h },
      earlier: page.reviews.where.not(id: review.id).order(created_at: :desc).limit(10).map { |r| PageReviewResource.new(r).to_h },
      canvas_url: page.served? && review.page_version.positive? ? Pages::Urls.canvas_url(page, latest_number(page, review)) : nil,
      canvas_origin: Pages::Urls.canvas_origin(page),
      page_id: page.id,
      can_close: review.gated? && review.open?,
      cable_stream: inertia_cable_stream(page)
    }
  end

  def submit
    review = load_review
    notes = Array(params[:notes]).map { |note| normalize_note(note) }
    Pages::Reviews.submit!(review: review, reviewer_name: current_user.name, user: current_user,
                           verdict: params[:verdict].to_s.presence_in(%w[looks_good needs_changes none]) || "none",
                           note: params[:note], notes: notes, via: "flow")
    redirect_back fallback_location: company_project_review_path(current_project, review), notice: "Review submitted"
  rescue ActiveRecord::RecordInvalid, Pages::Reviews::Refused => e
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

    reopened = Pages::Reviews.open!(page: review.page, session: session, note: review.note)
    redirect_to company_project_review_path(current_project, reopened), notice: "Review opened again"
  rescue Pages::Reviews::Refused => e
    redirect_back fallback_location: company_project_reviews_path(current_project), alert: e.message
  end

  private

  def load_review
    PageReview.where(project: current_project).find(params[:id])
  end

  def latest_number(page, review)
    review.open? ? page.latest_version : review.page_version
  end

  def normalize_note(note)
    raw = note.respond_to?(:to_unsafe_h) ? note.to_unsafe_h : note.to_h
    raw = raw.deep_transform_keys { |key| key.to_s.underscore }
    anchor = raw["anchor"].respond_to?(:to_h) ? raw["anchor"].to_h.compact.transform_values(&:to_s) : nil
    { "label" => raw["label"].to_s, "text" => raw["text"].to_s, "anchor" => anchor.presence }.compact
  end
end
