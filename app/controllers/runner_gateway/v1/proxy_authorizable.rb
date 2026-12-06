# frozen_string_literal: true

module RunnerGateway
  module V1
    # The callback proxy's checks (docs/design/agent-runtimes/runner-relay.md
    # §10.3; runner/protocol/PROTOCOL.md §5.8), shared by the two controllers
    # that make them: ProxiesController, which then forwards the request itself,
    # and ProxyAuthorizationsController, which answers the relay with where to
    # forward it. After the common checks of the application controller:
    #
    # 1. only an allow-listed route, method and path passes, else
    #    `404 route_not_allowed`;
    # 2. the request must carry the route's key of the session that holds this
    #    environment now, else `403 session_not_on_environment`.
    #
    # Every refusal of the proxy, the common ones included, carries
    # `X-Aixle-Runner-Refusal: <error>`, so the runner tells the gateway's own
    # refusal from the answer of the internal endpoint, which it passes on as it
    # is.
    module ProxyAuthorizable
      REFUSAL_HEADER = "X-Aixle-Runner-Refusal"
      ENVIRONMENT_HEADER = "X-Aixle-Runner-Environment"

      private

      # The route, the path below it and the environment, or nil after it has
      # rendered the refusal. `below` is the path as it was sent (percent-encoded).
      def authorize_proxy(route_name, method, below)
        route = Runners::Interface.proxy_route(route_name)
        unless route&.allows?(method, below)
          refuse(:not_found, "route_not_allowed", "The callback proxy does not forward #{method} to this route.")
          return nil
        end

        environment = @credential.runner_environment
        if session_holder(route, environment).nil?
          refuse(:forbidden, "session_not_on_environment", "The request carries no key of the session this machine runs now.")
          return nil
        end

        [ route, below, environment ]
      end

      # The service takes values, not the request: the session id and the
      # route's key are read from the headers here.
      def session_holder(route, environment)
        header = Runners::Interface.proxy_key_header(route)
        Runners::Interface.proxy_holder(route, environment,
                                        session_id: request.headers["X-Session-Id"],
                                        key: header && request.headers[header])
      end

      def refuse(status, error, message)
        response.set_header(REFUSAL_HEADER, error)
        super
      end
    end
  end
end
