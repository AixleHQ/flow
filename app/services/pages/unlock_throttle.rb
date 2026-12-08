# frozen_string_literal: true

module Pages
  # Failed unlocks, counted per address on a page and per page (§6.3): past either
  # limit the page refuses every unlock from that address, or from everyone, until
  # the window ends. The `pages` service sends the visitor's address.
  module UnlockThrottle
    PER_ADDRESS = 10
    PER_PAGE = 100
    WINDOW = 15.minutes

    module_function

    def locked?(page, ip)
      count(address_key(page, ip)) >= PER_ADDRESS || count(page_key(page)) >= PER_PAGE
    end

    def failed!(page, ip)
      [ address_key(page, ip), page_key(page) ].each do |key|
        Rails.cache.increment(key, 1, expires_in: WINDOW) || Rails.cache.write(key, 1, expires_in: WINDOW)
      end
      Rails.logger.info("[Pages::UnlockThrottle] page=#{page.public_id} failed unlock")
    end

    def count(key) = Rails.cache.read(key).to_i
    def address_key(page, ip) = "pages:unlock:#{page.id}:#{Digest::SHA256.hexdigest(ip.to_s)}"
    def page_key(page) = "pages:unlock:#{page.id}"
  end
end
