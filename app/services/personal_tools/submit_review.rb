# frozen_string_literal: true

module PersonalTools
  # A member's review through their own agent (docs/design/interactive-pages.md §6.9),
  # recorded under their name with `via: mcp`. A verdict closes the review; on one an
  # automatic step opened it also resolves the board task's review gate.
  class SubmitReview < Base
    LABELS = PageNote::LABELS

    tool do
      display_name "Submit Review"
      description "Submit your review of a page: a verdict (looks_good or needs_changes; omit it to leave notes " \
                  "only), a general note, and notes on places of the page. Your verdict closes the review: on one " \
                  "an interactive session opened, the session gets it; on one an automatic step opened, the board " \
                  "task moves on. Recorded under your name. `delivery` says whether it is on its way to that " \
                  "session (waiting) or cannot reach it because the session has ended (undeliverable)."
      audience :user
      tags :reviews
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
      param :review_id, type: :integer, required: true, description: "The review (see list_my_reviews)."
      param :verdict, type: :string, enum: %w[looks_good needs_changes], description: "Your verdict."
      param :note, type: :string, description: "A general note."
      param :page_version, type: :integer,
                           description: "The page version you reviewed. A verdict needs it once the page has a newer version " \
                                        "(`latest_version`) than the review opened on (`version`)."
      param :confirm_older_version, type: :boolean,
                                    description: "Give the verdict for page_version although a newer version is out. Only " \
                                                 "when the person knows about the newer version and says so."
      param :notes, type: :array, description: "Notes on places of the page.",
            items: { type: "object", required: [ "label" ],
                     properties: { label: { type: "string", enum: LABELS },
                                   text: { type: "string", description: "What to change, or the question." },
                                   flow_id: { type: "string", description: "The element's data-flow-id, if it has one." },
                                   quote: { type: "string", description: "The passage the note is about." } } }
    end

    def execute
      project = find_project!
      authorize!(project, :submit?, policy: Web::Company::Projects::ReviewsPolicy, project: project)
      review = PageReview.where(project: project).find_by(id: params[:review_id])
      raise NotFoundError, "Review not found" unless review

      submission = Pages::Reviews.submit!(review: review, reviewer_name: user.name, user: user,
                                          verdict: params[:verdict].presence || "none", note: params[:note],
                                          notes: notes, via: "mcp", page_version: params[:page_version],
                                          confirm_older: ActiveModel::Type::Boolean.new.cast(params[:confirm_older_version]) || false)
      success(review: ReviewRow.call(review.reload), submission_id: submission.id, delivery: submission.delivery_state)
    rescue Pages::Reviews::OlderVersion => e
      error("#{e.message} Ask the person, then pass page_version, with confirm_older_version: true if they stand by the older one.")
    rescue Pages::Reviews::Refused, ActiveRecord::RecordInvalid => e
      error(e.message)
    end

    private

    def notes
      Array(params[:notes]).map do |note|
        raw = note.to_h.stringify_keys
        anchor = raw.slice("flow_id", "quote").compact_blank
        { "label" => raw["label"].to_s, "text" => raw["text"].to_s, "anchor" => anchor.presence }.compact
      end
    end
  end
end
