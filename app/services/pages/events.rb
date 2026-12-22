# frozen_string_literal: true

module Pages
  # What a page's open browsers hear (§6.2): `pages` fans these out as server-sent
  # events from the `pages:events:<public_id>` channel; Flow's own screens reload
  # over Action Cable. Best effort: the browsers poll as a fallback.
  module Events
    module_function

    def channel(page) = "pages:events:#{page.public_id}"

    def message(message)
      page = message.page
      publish(page, "message", message: Pages::Serialize.message(message), status: page.chat_status,
                               waiting: page.waiting_count)
    end

    def version(page, version)
      publish(page, "version", version: version.number)
    end

    def status(page)
      publish(page, "status", status: page.chat_status, waiting: page.waiting_count)
    end

    def review(page)
      publish(page, "review", review: Pages::Serialize.open_review(page))
    end

    def state(page)
      publish(page, "state")
    end

    def publish(page, type, payload = {})
      BestEffortBroadcast.call(channel(page), context: "[Pages::Events] #{type}") { { type: type, **payload } }
      refresh_flow(page)
    end

    def refresh_flow(page)
      page.broadcast_refresh_to(page)
    rescue StandardError => e
      Rails.logger.warn("[Pages::Events] refresh failed: #{e.class}: #{e.message}")
    end
  end
end
