# frozen_string_literal: true

require_relative "../../lib/runner_trusted_proxies"

# The runner relay forwards a runner's ops read with the runner's address in
# X-Forwarded-For (docs/design/agent-runtimes/runner-relay.md §10.2.2), and
# `Rack::Attack`'s per-address throttle counts `req.ip`, which is Rack's: it skips the
# trusted proxies from the right of that chain. Both Rack's and Rails' defaults trust the
# private ranges; Settings.runners.trusted_proxies adds the in-cluster ranges that are not
# private, to both, so the two agree on the address. A malformed range fails the boot,
# naming RUNNERS_TRUSTED_PROXIES.
ranges = RunnerTrustedProxies.parse(Settings.runners.trusted_proxies)

if ranges.any?
  Rails.application.config.action_dispatch.trusted_proxies = ActionDispatch::RemoteIp::TRUSTED_PROXIES + ranges
  Rack::Request.ip_filter = RunnerTrustedProxies.ip_filter(Rack::Request.ip_filter, ranges)
end
