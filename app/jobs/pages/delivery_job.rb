# frozen_string_literal: true

module Pages
  # Drives Pages::Delivery for one page's messages or one review's feedback until
  # nothing is left, polling while the session starts, wakes or works. A chain gives
  # up after MAX_ATTEMPTS; the next message or review starts a new one.
  class DeliveryJob < ApplicationJob
    queue_as :default

    KINDS = %w[messages review].freeze
    POLL = 5.seconds
    MAX_ATTEMPTS = 360

    def self.kick(kind, id)
      return unless Rails.cache.write(chain_key(kind, id), true, unless_exist: true, expires_in: POLL * 6)

      perform_later(kind, id, 0)
    end

    def self.chain_key(kind, id) = "pages:delivery:#{kind}:#{id}"

    def perform(kind, id, attempt = 0)
      raise ArgumentError, "unknown delivery kind #{kind}" unless KINDS.include?(kind)

      result = deliver(kind, id)
      if result == :wait && attempt < MAX_ATTEMPTS
        Rails.cache.write(self.class.chain_key(kind, id), true, expires_in: POLL * 6)
        self.class.set(wait: POLL).perform_later(kind, id, attempt + 1)
      else
        Rails.cache.delete(self.class.chain_key(kind, id))
        # What arrived while this chain held the key would otherwise wait for the next event.
        self.class.kick(kind, id) if result == :done && pending?(kind, id)
      end
    end

    private

    def pending?(kind, id)
      case kind
      when "messages" then PageMessage.where(page_id: id, state: "queued").exists?
      when "review" then PageReviewSubmission.where(page_review_id: id, delivered_at: nil).exists?
      end
    end

    def deliver(kind, id)
      case kind
      when "messages" then (page = Page.find_by(id: id)) ? Pages::Delivery.messages(page) : :stop
      when "review" then (review = PageReview.find_by(id: id)) ? Pages::Delivery.review(review) : :stop
      end
    end
  end
end
