# frozen_string_literal: true

require "test_helper"

module Pages
  class UnlockThrottleTest < ActiveSupport::TestCase
    setup do
      # The test environment's cache is a null store, which would count nothing.
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      @page = create(:page)
    end

    def guess(ip, page: @page, right: false) = UnlockThrottle.attempt(page, ip) { right }

    test "ten failures lock one address out of a page, not the others, until the window ends" do
      (UnlockThrottle::PER_ADDRESS - 1).times { guess("203.0.113.7") }
      assert_equal :wrong, guess("203.0.113.7")

      assert_equal :locked, guess("203.0.113.7", right: true)
      assert_equal :unlocked, guess("198.51.100.2", right: true)
      assert_equal :unlocked, guess("203.0.113.7", page: create(:page), right: true)
      travel UnlockThrottle::WINDOW + 1.second do
        assert_equal :unlocked, guess("203.0.113.7", right: true)
      end
    end

    test "the addresses of one IPv6 /64 are one visitor, and its neighbour is another" do
      UnlockThrottle::PER_ADDRESS.times { |i| guess("2001:db8:1:2::#{i + 1}") }

      assert_equal :locked, guess("2001:db8:1:2:ffff::9", right: true)
      assert_equal :unlocked, guess("2001:db8:1:3::1", right: true)
    end

    test "an IPv4 address written as IPv6 is the same visitor, and an unreadable one is still counted" do
      (UnlockThrottle::PER_ADDRESS - 1).times { guess("203.0.113.7") }
      guess("::ffff:203.0.113.7")
      assert_equal :locked, guess("203.0.113.7", right: true)

      UnlockThrottle::PER_ADDRESS.times { guess("not-an-address") }
      assert_equal :locked, guess("not-an-address", right: true)
    end

    test "a hundred failures from anywhere lock out the addresses that failed, and nobody else" do
      UnlockThrottle::PER_PAGE.times { |i| guess("198.51.100.#{i}") }

      assert_equal :locked, guess("198.51.100.3", right: true)
      assert_equal :unlocked, guess("192.0.2.2", right: true)
      assert_equal :wrong, guess("192.0.2.1")
      assert_equal :locked, guess("192.0.2.1", right: true)
    end

    test "past the ceiling every address is locked out, so a pool of addresses gets no more tries" do
      UnlockThrottle::CEILING.times { |i| assert_equal :wrong, guess("10.0.#{i / 256}.#{i % 256}") }

      assert_equal :locked, guess("192.0.2.2", right: true)
    end

    # A second try from an address with no failures, sent while its first is still
    # being checked, past the page's limit.
    test "a try is counted before the password is compared" do
      UnlockThrottle::PER_PAGE.times { |i| guess("198.51.100.#{i}") }

      first = UnlockThrottle.attempt(@page, "192.0.2.1") do
        assert_equal :locked, guess("192.0.2.1", right: true)
        false
      end

      assert_equal :wrong, first
    end

    test "only a wrong password counts: a match or an error is taken back" do
      (UnlockThrottle::PER_ADDRESS * 2).times { assert_equal :unlocked, guess("203.0.113.7", right: true) }
      assert_raises(RuntimeError) { UnlockThrottle.attempt(@page, "203.0.113.7") { raise "database gone" } }

      UnlockThrottle::PER_ADDRESS.times { assert_equal :wrong, guess("203.0.113.7") }
      assert_equal :locked, guess("203.0.113.7", right: true)
    end
  end
end
