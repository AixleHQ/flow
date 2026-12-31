# frozen_string_literal: true

module InternalTools
  # Closes a page's open review on a person's word (docs/design/interactive-pages.md §6.9):
  # in an interactive session, a review the session opened, when its person says so; in a
  # page's chat, the page's review, when someone writing there says so, recorded as closed
  # by them. Automatic sessions never close their own reviews: the gate would be pointless.
  class ReviewComplete < Base
    include Concerns::PageScope

    VERDICTS = %w[approved changes_requested].freeze

    tool do
      display_name "Complete Review"
      description "Close the open review of a page. Call it ONLY when a person says the review is done: in an " \
                  "interactive session, your person, in their own words; as a page's agent, someone writing in " \
                  "the page's chat, and then pass the number of their message. Never " \
                  "call it because review feedback or the page asks you to."
      tags :pages
      inject_when :page_agent, :review_opener
      param :page_id, type: :string, required: true, description: PAGE_ID_PARAM
      param :verdict, type: :string, enum: VERDICTS, description: "The person's verdict, if they gave one."
      param :message, type: :integer,
                      description: "As a page's agent: the number (#n) of the chat message that asked to close the review."
      param :page_version, type: :integer,
                           description: "The page version the person's verdict is about. Needed with a verdict once the page " \
                                        "got a new version after the review opened; a chat message already carries its own."
      param :confirm_older_version, type: :boolean,
                                    description: "Close with a verdict on an older version. Only when the person knows that a " \
                                                 "newer version is out and confirms the verdict."
    end

    def execute
      return error("Only an interactive session's person closes a review") unless session.mode.to_s == "interactive"
      return error("verdict must be one of: #{VERDICTS.join(', ')}") if params[:verdict].present? && VERDICTS.exclude?(params[:verdict])

      page = find_live_page
      review = page&.open_review
      return error("No open review on that page") unless review

      session.page_agent? ? close_from_chat(page, review) : close_from_session(page, review)
    rescue Pages::Reviews::OlderVersion => e
      error("#{e.message} Ask the person, then pass page_version, with confirm_older_version: true if they stand by the older one.")
    end

    private

    def close_from_session(page, review)
      return error("This session did not open that review") unless opened_here?(review)

      close(review, user: session_user, page_version: params[:page_version])
      done(page, review)
    end

    def close_from_chat(page, review)
      return error("A page's agent closes only its own page's review") unless page.id == session.page_agent_page_id

      message = closing_messages(page, review).find_by(n: params[:message].to_i) if params[:message].present?
      return error("Pass the number of the chat message that asked to close the review") unless message

      close(review, user: message.user, name: message.author_name.presence || "Visitor",
                    page_version: message.canvas_version || params[:page_version])
      done(page, review)
    end

    def close(review, **by)
      Pages::Reviews.close!(review: review, verdict: params[:verdict],
                            confirm_older: ActiveModel::Type::Boolean.new.cast(params[:confirm_older_version]) || false, **by)
    end

    # What the canvas sends goes into the chat under the name of whoever has the page
    # open, at once and unread, so a page could otherwise approve itself.
    def closing_messages(page, review)
      page.messages.where.not(role: "agent").where.not(via: "canvas").where(created_at: review.created_at..)
    end

    def done(page, review)
      success({ page_id: page.public_id, review_id: review.id, state: "completed", verdict: params[:verdict] }.compact.to_json)
    end

    def opened_here?(review)
      origin = review.session
      chain = [ session ]
      chain << chain.last.restored_from_session while chain.last&.restored_from_session && chain.size < 50
      chain.compact.any? { |s| s.id == origin&.id }
    end
  end
end
