# frozen_string_literal: true

module Pages
  # The shapes the internal API hands `pages`, and the events carry. No run id,
  # session id, log line or exception text ever goes out (§6.5).
  module Serialize
    module_function

    def state(page)
      {
        public_id: page.public_id,
        title: page.title,
        state: page.state.to_s,
        password_version: page.password_version,
        flow_url: page.password_access? ? nil : FlowLinks.page_entry(page),
        chat: page.chat_enabled?,
        latest_version: page.latest_version,
        versions: page.versions.map { |v| version(v) },
        status: page.chat_status,
        waiting: page.waiting_count,
        review: open_review(page),
        app: page.app_open? && page.chat_enabled?,
        app_generation: page.app_generation,
        app_available: Pages::AppTarget.available?(page)
      }
    end

    def version(version)
      documents = Pages::Documents.paths(version)
      { number: version.number, created_at: version.created_at.iso8601, documents: documents.presence }.compact
    end

    def message(message)
      {
        n: message.n,
        role: message.role.to_s,
        author: message.author_name.presence || default_author(message),
        verified: message.role.to_s != "visitor",
        body: message.body,
        text: message.text,
        notes: message.notes,
        reply_to: message.reply_to_n,
        via: message.via.to_s,
        canvas_version: message.canvas_version,
        at: message.created_at&.iso8601
      }
    end

    def open_review(page)
      review = page.open_review
      return nil unless review

      { id: review.id, note: review.note.to_s, page_version: review.page_version, mode: review.mode.to_s }
    end

    def default_author(message)
      message.agent? ? "Agent" : "Visitor"
    end
  end
end
