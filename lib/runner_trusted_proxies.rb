# frozen_string_literal: true

require "ipaddr"

# The extra proxy ranges of `Settings.runners.trusted_proxies` (RUNNERS_TRUSTED_PROXIES),
# whose X-Forwarded-For the app trusts: the runner relay forwards a runner's ops read with
# the runner's address in it (docs/design/agent-runtimes/runner-relay.md §10.2.2).
# `config/initializers/runner_trusted_proxies.rb` installs them. Required there, not
# autoloaded: an initializer cannot depend on a reloadable constant.
module RunnerTrustedProxies
  SETTING = "RUNNERS_TRUSTED_PROXIES"

  # The ranges a comma-separated list of CIDRs names. A malformed entry raises an error that
  # names the setting and the entry.
  def self.parse(list)
    list.to_s.split(",").map(&:strip).compact_blank.map do |cidr|
      IPAddr.new(cidr)
    rescue IPAddr::Error
      raise ArgumentError, "#{SETTING} must be a comma-separated list of CIDR ranges; #{cidr.inspect} is not one"
    end
  end

  # Rack's `ip_filter`: what `default` trusts, and the addresses inside `ranges`.
  def self.ip_filter(default, ranges)
    lambda do |ip|
      next true if default.call(ip)

      begin
        address = IPAddr.new(ip)
        ranges.any? { |range| range.include?(address) }
      rescue IPAddr::Error
        false
      end
    end
  end
end
