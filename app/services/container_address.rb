# frozen_string_literal: true

# Where the browser reaches a session's containers: `<base>/t/<route token>/…`.
#
# With SESSIONS_DOMAIN set, every session answers on a host of its own,
# `<route token>.<SESSIONS_DOMAIN>`, so a page a container serves shares an origin
# neither with the app nor with another session. Without it, all of them answer on
# TRAEFIK_HTTP_BASE. The path is the same either way: the IDE is started with it as
# its base path, and the runner relay reads the token from it.
module ContainerAddress
  module_function

  def http_base(route_token)
    on_own_host(Settings.traefik.http_base, route_token)
  end

  def ws_base(route_token)
    on_own_host(Settings.traefik.ws_base, route_token)
  end

  def host(route_token)
    own_host(route_token) || shared_host
  end

  def per_session?
    sessions_domain.present?
  end

  # Whether containers answer on another host than the app, where the browser sends
  # none of the app's cookies (ContainerTicket).
  def separate_host?
    per_session? || (shared_host.present? && !shared_host.casecmp?(app_host.to_s))
  end

  # Whether a request for this session came in on the host the session answers on.
  # Only a host per session makes the answer matter: any other host, the app's
  # included, would put the container back into an origin it must not share.
  def served_on?(forwarded_host, route_token)
    return true unless per_session?

    own_host(route_token).casecmp?(forwarded_host.to_s.split(":").first.to_s)
  end

  def own_host(route_token)
    "#{route_token}.#{sessions_domain}" if per_session?
  end

  def on_own_host(base, route_token)
    return base unless per_session?

    URI.parse(base.to_s).tap { |uri| uri.host = own_host(route_token) }.to_s
  end

  def sessions_domain
    Settings.traefik.sessions_domain.to_s.strip.presence
  end

  def shared_host
    URI.parse(Settings.traefik.http_base.to_s).host
  rescue URI::InvalidURIError
    nil
  end

  def app_host
    Settings.domain.to_s.split(":").first
  end
end
