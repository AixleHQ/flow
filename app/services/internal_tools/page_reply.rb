# frozen_string_literal: true

module InternalTools
  # The page agent's answer to the messages it was given (docs/design/interactive-pages.md
  # §6.5): Markdown for the chat and, with `canvas`, the content folder as the next version;
  # `app` opens or closes the page's App tab, `reload_app` reloads it wherever it is open.
  class PageReply < Base
    tool do
      display_name "Reply on Page"
      description "Answer the page's visitors: your reply (Markdown) appears in the page's chat for everyone " \
                  "with the password. Pass canvas: true when you changed /workspace/pages/<id>/content/, and " \
                  "Flow publishes it as the next version with your reply; the same files as the latest version " \
                  "make no new one. Answer every message the prompt named: with one message, call it once; with " \
                  "several, answer each on its own with reply_to, so people find the answer under their question."
      tags :pages
      inject_when :page_agent
      user_attachable false
      always_load
      param :text, type: :string,
                   description: "Your reply, in Markdown. Leave it out only to open, close or reload the App " \
                                "tab without a word in the chat."
      param :reply_to, type: :integer,
                       description: "The number of the one message this answers. Leave it out when the reply " \
                                    "answers everything you were given."
      param :canvas, type: :boolean, description: "Publish the content folder as the next version with this reply."
      param :app, type: :boolean,
                  description: "true opens the page's App tab on the app you serve on port #{Pages::AppTarget::PORT}; " \
                               "false closes it. Leave it out to keep the tab as it is."
      param :reload_app, type: :boolean,
                         description: "true reloads the App tab for everyone who has it open, and opens it where " \
                                      "it is closed: pass it after you restarted your app's server, so people " \
                                      "see the new one. Leave it out otherwise: a reload loses what people were " \
                                      "doing in the app."
    end

    def execute
      page = Page.find_by(id: session.page_agent_page_id, project_id: session.project_id)
      return error("This session is not a page's agent") unless page
      return error("The page is not live") unless page.live?

      text = params[:text].to_s.strip
      canvas = ActiveModel::Type::Boolean.new.cast(params[:canvas])
      app = ActiveModel::Type::Boolean.new.cast(params[:app]) unless params[:app].nil?
      reload = ActiveModel::Type::Boolean.new.cast(params[:reload_app]) || false
      return error("reload_app opens the App tab: leave app out") if reload && app == false

      app = true if reload
      return toggle_app(page, app, reload) if text.blank? && !app.nil? && !canvas
      return error("text is required") if text.blank?
      return error("The reply is too long (at most #{PageMessage::REPLY_MAX_BYTES / 1024} KB)") if text.bytesize > PageMessage::REPLY_MAX_BYTES

      asked = page.messages.current_conversation(page).where.not(role: "agent").find_by(n: params[:reply_to]) if params[:reply_to].present?
      return error("There is no message #{params[:reply_to]} to answer") if params[:reply_to].present? && asked.nil?

      version = publish_canvas(page) if canvas
      unchanged = version.present? && !version.previously_new_record?
      version = nil if unchanged
      message = record_reply(page, text, version, app, reload, asked)
      Pages::Events.message(message)
      Pages::Events.state(page) if page.saved_change_to_app_open? || reload
      Pages::DeliveryJob.kick("messages", page.id)
      success({ n: message.n, version: version&.number, canvas_unchanged: (true if unchanged) }.compact.to_json)
    rescue Pages::Snapshot::Failed, Pages::Bundle::Invalid => e
      error("The canvas was not published: #{e.message}. Fix the folder and reply again.")
    end

    private

    def toggle_app(page, app, reload)
      page.with_lock { page.update!(app_attributes(page, app, reload)) }
      Pages::Events.state(page) if page.saved_change_to_app_open? || reload
      success({ app: app, reloaded: (true if reload) }.compact.to_json)
    end

    def app_attributes(page, app, reload)
      { session_failures: 0, app_open: app, app_generation: (page.app_generation + 1 if reload) }.compact
    end

    def publish_canvas(page)
      Pages::Bundle.ingest!(page: page, tarball: Pages::Snapshot.read!(session, Pages::Workspace.content_dir(page)),
                            source: "reply", session: session)
    end

    def record_reply(page, text, version, app, reload, asked)
      page.with_lock do
        given = page.messages.where(state: "delivered")
        given = given.where(id: asked.id) if asked
        asked ||= given.first if given.one?
        given.update_all(state: "answered")
        page.update!(app_attributes(page, app, reload))
        page.messages.create!(n: page.next_message_number!, role: "agent", author_name: "Agent", body: text,
                              via: "page", reply_to_n: asked&.thread_n, state: "answered", canvas_version: version&.number,
                              conversation: page.conversation_number)
      end
    end
  end
end
