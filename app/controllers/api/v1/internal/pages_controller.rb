# frozen_string_literal: true

module Api
  module V1
    module Internal
      # The calls the `pages` service makes for the pages domain (docs/design/interactive-pages.md
      # §6.2, §6.5): a page's state, unlocking, the chat, waking its agent, reviews from
      # visitors, and where its live app answers. Authenticated by `PAGES_INTERNAL_TOKEN`
      # as `Authorization: Bearer`; an app with no token set refuses every call. No run id,
      # session id, log line or exception text is ever returned.
      class PagesController < Api::V1::Internal::ApplicationController
        VISITOR_NAME_MAX = 60
        VISITOR_SUBMISSIONS_PER_REVIEW = 100

        before_action :authenticate_pages!
        before_action :load_page

        def show
          render json: Pages::Serialize.state(@page)
        end

        def unlock
          return head :forbidden unless @page.password_access?

          case Pages::UnlockThrottle.attempt(@page, params[:ip]) { @page.password_matches?(params[:password].to_s) }
          when :locked then head :too_many_requests
          when :wrong then head :unauthorized
          else render json: { password_version: @page.password_version }
          end
        end

        def messages
          after = params[:after].to_i
          list = @page.messages.current_conversation(@page).where("n > ?", after).order(:n).limit(500)
          render json: { messages: list.map { |message| Pages::Serialize.message(message) } }
        end

        def create_message
          return head :conflict unless @page.live? && @page.chat_enabled?

          notes = Pages::Comments.notes(params[:notes])
          return head :unprocessable_content if Pages::Comments.refusal(notes)

          body = Pages::Comments.body(params[:text].to_s.strip, notes)
          return head :unprocessable_content if body.blank?
          return head :content_too_large if body.bytesize > PageMessage::MAX_BYTES
          return head :too_many_requests if @page.waiting_count >= PageMessage::QUEUE_LIMIT

          message = @page.messages.create!(
            n: @page.next_message_number!, role: "visitor", author_name: params[:name].to_s.strip.truncate(VISITOR_NAME_MAX).presence,
            body: body, notes: notes, reply_to_n: Pages::Threads.root(@page, params[:reply_to]), via: params[:via].to_s == "canvas" ? "canvas" : "page", state: "queued",
            canvas_version: params[:canvas_version].presence&.to_i, conversation: @page.conversation_number
          )
          Pages::Events.message(message)
          Pages::DeliveryJob.kick("messages", @page.id)
          render json: { n: message.n }, status: :accepted
        end

        def wake
          return head :conflict unless @page.live? && @page.chat_enabled?

          Pages::Agent.ensure_running(@page)
          head :accepted
        rescue Pages::Agent::Refused
          head :conflict
        end

        def create_review
          review = @page.open_review
          return head :conflict unless review && review.id == params[:review_id].to_i
          return head :too_many_requests if review.submissions.where(verified: false).count >= VISITOR_SUBMISSIONS_PER_REVIEW

          notes = Array(params[:notes]).map { |note| PageNote.normalize(note) }
          return head :content_too_large if notes.to_json.bytesize + params[:note].to_s.bytesize > PageReview::MAX_BYTES

          Pages::Reviews.submit!(review: review, reviewer_name: params[:name].to_s.strip.presence || "Visitor",
                                 verdict: params[:verdict].to_s.presence_in(%w[looks_good needs_changes none]) || "none",
                                 note: params[:note], notes: notes, via: "page", page_version: params[:page_version],
                                 confirm_older: ActiveModel::Type::Boolean.new.cast(params[:confirm_older_version]) || false)
          head :created
        rescue Pages::Reviews::OlderVersion
          head :precondition_failed
        rescue ActiveRecord::RecordInvalid, Pages::Reviews::Refused
          head :unprocessable_content
        end

        def app_target
          return head :not_found unless @page.app_open? && @page.chat_enabled?

          target = Pages::AppTarget.for(@page)
          return head :conflict unless target

          render json: { url: target, headers: {} }
        end

        private

        def authenticate_pages!
          expected = Settings.pages.internal_token.to_s
          given = request.authorization.to_s[/\ABearer (\S+)\z/, 1].to_s
          valid = expected.present? && given.present? &&
                  ActiveSupport::SecurityUtils.secure_compare(Digest::SHA256.hexdigest(given), Digest::SHA256.hexdigest(expected))
          head :unauthorized unless valid
        end

        def load_page
          @page = Page.find_by(public_id: params[:public_id].to_s.downcase)
          return head :not_found unless @page
          head :gone unless @page.served? && Pages::Urls.enabled?
        end
      end
    end
  end
end
