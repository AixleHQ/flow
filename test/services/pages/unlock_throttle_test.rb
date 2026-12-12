# frozen_string_literal: true

require "test_helper"

module Pages
  class UnlockThrottleTest < ActiveSupport::TestCase
    setup do
      # The test environment's cache is a null store, which would count nothing.
      Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
      @page = create(:page)
    end

    test "ten failures lock one address out of a page, not the others, until the window ends" do
      (UnlockThrottle::PER_ADDRESS - 1).times { UnlockThrottle.failed!(@page, "203.0.113.7") }
      assert_not UnlockThrottle.locked?(@page, "203.0.113.7")

      UnlockThrottle.failed!(@page, "203.0.113.7")

      assert UnlockThrottle.locked?(@page, "203.0.113.7")
      assert_not UnlockThrottle.locked?(@page, "198.51.100.2")
      assert_not UnlockThrottle.locked?(create(:page), "203.0.113.7")
      travel UnlockThrottle::WINDOW + 1.second do
        assert_not UnlockThrottle.locked?(@page, "203.0.113.7")
      end
    end

    test "a hundred failures from anywhere lock out the addresses that failed, and nobody else" do
      UnlockThrottle::PER_PAGE.times { |i| UnlockThrottle.failed!(@page, "198.51.100.#{i}") }

      assert UnlockThrottle.locked?(@page, "198.51.100.3")
      assert_not UnlockThrottle.locked?(@page, "192.0.2.1")

      UnlockThrottle.failed!(@page, "192.0.2.1")

      assert UnlockThrottle.locked?(@page, "192.0.2.1")
    end
  end
end
