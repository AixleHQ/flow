# frozen_string_literal: true

module RunnerGateway
  module V1
    # `POST /runner/v1/proxy-authorizations` (docs/design/agent-runtimes/runner-relay.md
    # §10.3; runner/protocol/PROTOCOL.md §5.8): the runner relay asking whether a
    # callback request of a host runner may be forwarded, and where. The relay
    # receives `ANY /runner/v1/proxy/:route/*` itself and streams the request and
    # the answer, so this request is short and holds no Rails thread while the
    # answer streams.
    #
    # It carries what the proxied request carried, less its body: the runner's
    # bearer and `X-Aixle-Runner-*` headers, the session and key headers
    # (`X-Session-Id`, `X-Session-Key`, `X-Agent-Key`, `X-Git-Key`,
    # `X-Azure-Git-Key`, `X-Cloud-Key`), and in the query `route`, `method` and
    # `path`, the path below the route as it was sent (percent-encoded). It goes
    # through the standard check order, the flag and `Rack::Attack` like the
    # request it replaces, then ProxyAuthorizable's checks, and answers the same
    # refusals, with `X-Aixle-Runner-Refusal`, or `200` with the address to forward
    # to and the headers to add:
    #
    #     {"upstream": "http://mcp:4001/action_mcp", "headers": {"X-Aixle-Runner-Environment": "42"}}
    #
    # The relay appends the request's own query string to `upstream`.
    class ProxyAuthorizationsController < ApplicationController
      include ProxyAuthorizable

      before_action { authenticate(:access) }

      def create
        query = request.query_parameters
        route, below, environment = authorize_proxy(query["route"].to_s, query["method"].to_s, query["path"].to_s)
        return if route.nil?

        response.set_header("Cache-Control", "no-store")
        render json: {
          upstream: Runners::Interface.proxy_upstream_url(route, below, nil).to_s,
          headers: { ENVIRONMENT_HEADER => environment.id.to_s }
        }
      end
    end
  end
end
