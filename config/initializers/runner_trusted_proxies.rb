# frozen_string_literal: true

# The runner relay forwards a runner's ops read with the runner's address in
# X-Forwarded-For (docs/design/agent-runtimes/runner-relay.md §10.2.2), and
# `Rack::Attack`'s per-address throttle counts `req.ip`, which is Rack's: it skips the
# trusted proxies from the right of that chain. Both Rack's and Rails' defaults trust the
# private ranges; Settings.runners.trusted_proxies adds the in-cluster ranges that are not
# private, to both, so the two agree on the address.
ranges = Settings.runners.trusted_proxies.to_s.split(",").map(&:strip).compact_blank.map { |cidr| IPAddr.new(cidr) }

if ranges.any?
  Rails.application.config.action_dispatch.trusted_proxies = ActionDispatch::RemoteIp::TRUSTED_PROXIES + ranges

  default_filter = Rack::Request.ip_filter
  Rack::Request.ip_filter = lambda do |ip|
    next true if default_filter.call(ip)

    begin
      address = IPAddr.new(ip)
      ranges.any? { |range| range.include?(address) }
    rescue IPAddr::Error
      false
    end
  end
end
