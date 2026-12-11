# frozen_string_literal: true

module Pages
  # Failed unlocks, counted per address on a page and per page (§6.3). Past its own
  # limit an address is refused until the window ends. Past the page's limit, every
  # address that has failed in the window is refused: guessing from many addresses
  # is down to one try each, and a visitor who has not failed still gets in, so
  # nobody can close a page to its readers by guessing at it.
  # The `pages` service sends the visitor's address.
  module UnlockThrottle
    PER_ADDRESS = 10
    PER_PAGE = 100
    WINDOW = 15.minutes

    module_function

    def locked?(page, ip)
      failures = count(address_key(page, ip))
      failures >= PER_ADDRESS || (failures.positive? && count(page_key(page)) >= PER_PAGE)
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
