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
                  "give a verdict and leave notes. Returns the page's address and the review's screen in Flow " \
                  "(review_url), for a member to open. You do not wait: in an interactive " \
                  "session feedback arrives as files under /workspace/pages/<id>/reviews/ with a prompt, and the " \
                  "first verdict, anyone's, closes the review; in an automatic step the board task waits until a " \
                  "project member closes the review, and the next run finds the feedback beside the page. A page " \
                  "has at most one open review."
      tags :pages
      availability ->(ctx) { ctx.project.present? && Pages::Availability.enabled_for?(ctx.project) }
      unavailable_message "Interactive pages are off for this project."
      param :page_id, type: :string, required: true, description: PAGE_ID_PARAM
      param :note, type: :string, description: "What reviewers should look at."
      param :on_pass, type: :string, description: "#{Gates::Route::PARAMS[:on_pass]} Automatic steps only: the " \
                                                  "review passes when it is approved."
      param :on_fail, type: :string, description: "#{Gates::Route::PARAMS[:on_fail]} Automatic steps only: the " \
                                                  "review fails when it asks for changes."
    end

    def execute
      return error("A page's own agent cannot open reviews") if session.page_agent?

      page = editable_page
      return error(page_unavailable) unless page

      review = Pages::Reviews.open!(page: page, session: session, note: params[:note], route: route)
      success(page_json(page, review_id: review.id, review_url: FlowLinks.review(review), mode: review.mode.to_s,
                              gate: review.gate_id.present?))
    rescue Pages::Reviews::Refused, Gates::Route::UnknownColumn => e
      error(e.message)
    end

    private

    def route
      task = session.step_run&.workflow_run&.board_task
      return {} unless task && session.mode.to_s != "interactive"

      Gates::Route.columns(task.project, on_pass: params[:on_pass], on_fail: params[:on_fail])
    end
  end
end
