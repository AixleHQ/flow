# frozen_string_literal: true

module RequestLog
  # The address Rails resolves through its trusted proxies, never the X-Real-IP header:
  # the load balancer passes that one on as the client wrote it. `remote_ip` raises when
  # Client-IP and X-Forwarded-For disagree; the line must keep an address all the same,
  # and Rack's `ip` reads X-Forwarded-For the same way and ignores Client-IP.
  def self.client_ip(request)
    request.remote_ip
  rescue ActionDispatch::RemoteIp::IpSpoofAttackError
    request.ip
  end
end
