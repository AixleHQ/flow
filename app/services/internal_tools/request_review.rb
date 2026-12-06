# frozen_string_literal: true

module InternalTools
  # Opens a review on a page this session can edit (docs/design/interactive-pages.md
  # §6.9). Nothing waits in the session. An automatic step's board task waits on a
  # review gate; an interactive session gets the feedback as it comes.
  class RequestReview < Base
    include Concerns::PageScope

    tool do
      display_name "Request Review"
      description "Open a review of a page you can edit: anyone the page is shared with can mark places on it, " \
                  "give a verdict and leave notes. Returns the page's address. You do not wait: in an interactive " \
                  "session feedback arrives as files under /workspace/pages/<id>/reviews/ with a prompt; in an " \
                  "automatic step the board task waits until a project member closes the review, and the next run " \
                  "finds the feedback beside the page. A page has at most one open review."
      tags :pages
      availability ->(ctx) { ctx.project.present? && Pages::Availability.enabled_for?(ctx.project) }
      unavailable_message "Interactive pages are off for this project."
      param :page_id, type: :string, required: true, description: PAGE_ID_PARAM
      param :note, type: :string, description: "What reviewers should look at."
    end

    def execute
      return error("A page's own agent cannot open reviews") if session.page_agent?

      page = editable_page
      return error(page_unavailable) unless page

      review = Pages::Reviews.open!(page: page, session: session, note: params[:note])
      success(page_json(page, review_id: review.id, mode: review.mode.to_s, gate: review.gate_id.present?))
    rescue Pages::Reviews::Refused => e
      error(e.message)
    end
  end
end
