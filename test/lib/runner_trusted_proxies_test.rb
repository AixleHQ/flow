# frozen_string_literal: true

require "test_helper"
require_relative "../../lib/runner_trusted_proxies"

class RunnerTrustedProxiesTest < ActiveSupport::TestCase
  test "parse reads a comma-separated list of CIDRs, blanks ignored" do
    assert_equal [], RunnerTrustedProxies.parse(nil)
    assert_equal [], RunnerTrustedProxies.parse(" , ")
    assert_equal [ IPAddr.new("100.64.0.0/10"), IPAddr.new("2001:db8::/32") ], RunnerTrustedProxies.parse("100.64.0.0/10, 2001:db8::/32,")
  end

  test "parse refuses a malformed range with an error that names RUNNERS_TRUSTED_PROXIES" do
    [ "100.64.0.0/10,not-a-range", "10.0.0.0/99", "300.1.1.1" ].each do |list|
      error = assert_raises(ArgumentError, list) { RunnerTrustedProxies.parse(list) }
      assert_includes error.message, "RUNNERS_TRUSTED_PROXIES"
    end
  end

  test "ip_filter trusts what the default trusts and the addresses inside the ranges" do
    filter = RunnerTrustedProxies.ip_filter(->(ip) { ip == "10.0.0.1" }, RunnerTrustedProxies.parse("100.64.0.0/10"))

    assert filter.call("10.0.0.1")
    assert filter.call("100.64.3.4")
    assert_not filter.call("203.0.113.9")
    assert_not filter.call("not an address")
  end
end
