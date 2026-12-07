# frozen_string_literal: true

module InternalTools
  # The page agent's answer to the messages it was given (docs/design/interactive-pages.md
  # §6.5): Markdown for the chat and, with `canvas`, the content folder as the next version;
  # `app` opens or closes the page's App tab.
  class PageReply < Base
    tool do
      display_name "Reply on Page"
      description "Answer the page's visitors: your reply (Markdown) appears in the page's chat for everyone " \
                  "with the password. Pass canvas: true when you changed /workspace/pages/<id>/content/, and " \
                  "Flow publishes it as the next version with your reply; the same files as the latest version " \
                  "make no new one. Call it once per prompt, after you have read every message the prompt named."
      tags :pages
      inject_when :page_agent
      user_attachable false
      always_load
      param :text, type: :string,
                   description: "Your reply, in Markdown. Leave it out only to open or close the App tab " \
                                "without a word in the chat."
      param :canvas, type: :boolean, description: "Publish the content folder as the next version with this reply."
      param :app, type: :boolean,
                  description: "true opens the page's App tab on the app you serve on port #{Pages::AppTarget::PORT}; " \
                               "false closes it. Leave it out to keep the tab as it is."
    end

    def execute
      page = Page.find_by(id: session.page_agent_page_id, project_id: session.project_id)
      return error("This session is not a page's agent") unless page
      return error("The page is not live") unless page.live?

      text = params[:text].to_s.strip
      canvas = ActiveModel::Type::Boolean.new.cast(params[:canvas])
      app = ActiveModel::Type::Boolean.new.cast(params[:app]) unless params[:app].nil?
      return toggle_app(page, app) if text.blank? && !app.nil? && !canvas
      return error("text is required") if text.blank?
      return error("The reply is too long (at most #{PageMessage::REPLY_MAX_BYTES / 1024} KB)") if text.bytesize > PageMessage::REPLY_MAX_BYTES

      version = publish_canvas(page) if canvas
      unchanged = version.present? && !version.previously_new_record?
      version = nil if unchanged
      message = record_reply(page, text, version, app)
      Pages::Events.message(message)
      Pages::Events.state(page) if page.saved_change_to_app_open?
      Pages::DeliveryJob.kick("messages", page.id)
      success({ n: message.n, version: version&.number, canvas_unchanged: (true if unchanged) }.compact.to_json)
    rescue Pages::Snapshot::Failed, Pages::Bundle::Invalid => e
      error("The canvas was not published: #{e.message}. Fix the folder and reply again.")
    end

    private

    def toggle_app(page, app)
      page.update!(app_open: app, session_failures: 0)
      Pages::Events.state(page) if page.saved_change_to_app_open?
      success({ app: app }.to_json)
    end

    def publish_canvas(page)
      Pages::Bundle.ingest!(page: page, tarball: Pages::Snapshot.read!(session, Pages::Workspace.content_dir(page)),
                            source: "reply", session: session)
    end

    def record_reply(page, text, version, app)
      page.with_lock do
        page.messages.where(state: "delivered").update_all(state: "answered")
        page.update!({ session_failures: 0, app_open: app }.compact)
        page.messages.create!(n: page.next_message_number!, role: "agent", author_name: "Agent", body: text,
                              via: "page", state: "answered", canvas_version: version&.number,
                              conversation: page.conversation_number)
      end
    end
  end
end
