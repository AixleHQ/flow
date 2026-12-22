# frozen_string_literal: true

module Pages
  # Failed unlocks, counted per address on a page and per page (§6.3). Past its own
  # limit an address is refused until the window ends. Past the page's limit, every
  # address that has failed in the window is refused: a visitor who has not failed
  # still gets in, so nobody can close a page to its readers by guessing at it. Past
  # the ceiling every address is refused, which bounds guessing from a pool of
  # addresses that each try once.
  # The `pages` service sends the visitor's address.
  module UnlockThrottle
    PER_ADDRESS = 10
    PER_PAGE = 100
    CEILING = 500
    WINDOW = 15.minutes

    module_function

    # Yields when the address may try a password, and returns :unlocked when the
    # block says it matched, :wrong when it did not, or :locked without yielding.
    # The try is counted before the block runs and taken back unless it is wrong,
    # so tries sent together cannot all pass a check made before any of them failed.
    def attempt(page, ip)
      keys = [ address_key(page, ip), page_key(page) ]
      address, total = keys.map { |key| change(key, 1) }
      unless address <= PER_ADDRESS && total <= CEILING && (address <= 1 || total <= PER_PAGE)
        keys.each { |key| change(key, -1) }
        return :locked
      end

      matched = nil
      begin
        matched = yield ? true : false
      ensure
        keys.each { |key| change(key, -1) } unless matched == false
      end
      return :unlocked if matched

      Rails.logger.info("[Pages::UnlockThrottle] page=#{page.public_id} failed unlock")
      :wrong
    end

    def change(key, amount)
      if amount.positive?
        Rails.cache.increment(key, amount, expires_in: WINDOW).to_i
      else
        Rails.cache.decrement(key, -amount, expires_in: WINDOW).to_i
      end
    end

    def address_key(page, ip) = "pages:unlock:#{page.id}:#{Digest::SHA256.hexdigest(address(ip))}"

    # One IPv6 subscriber holds a /64, so each of its addresses would otherwise
    # be a visitor who has not failed yet.
    def address(ip)
      parsed = IPAddr.new(ip.to_s)
      parsed = parsed.native if parsed.ipv4_mapped?
      parsed.ipv6? ? parsed.mask(64).to_s : parsed.to_s
    rescue IPAddr::Error
      ip.to_s
    end
    def page_key(page) = "pages:unlock:#{page.id}"
  end
end
