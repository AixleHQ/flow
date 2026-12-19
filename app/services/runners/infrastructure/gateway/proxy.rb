# frozen_string_literal: true

module Runners
  module Infrastructure
    module Gateway
      # The callback proxy (docs/design/agent-runtimes/DESIGN.md §6.6, §6.9.3;
      # runner/protocol/PROTOCOL.md §5.8). An agent on a runner cannot reach the
      # platform's internal address, so it calls a proxy on 127.0.0.1 next to it:
      # the proxy sidecar of its container, or with `network: host` the host
      # runner's own listener. That proxy relays to the host runner, which adds
      # the environment credential and calls `ANY /runner/v1/proxy/:route/*` on
      # the gateway, which forwards the request to the internal endpoint.
      #
      # This module is the platform's half of the contract:
      #
      # - local_url: the address a runner session is given for a callback
      #   (RunnerRuntime#callback_url), `http://127.0.0.1:<port>/<route>`;
      # - ROUTES: the allow-list, decision 7 of task 8b; nothing else passes;
      # - holder: whether a forwarded request carries a session key of the
      #   session that holds the environment now;
      # - upstream_url: where the gateway forwards a route to.
      module Proxy
        LOOPBACK = "127.0.0.1"

        # One allow-listed route: its path segment, the callback it stands for
        # (ContainerRuntime::CallbackUrls), the methods it takes, whether a path
        # below it passes (`prefix`, the first segment it must start with) and
        # the session key it is checked by.
        Route = Data.define(:name, :callback, :verbs, :prefix, :key) do
          # Whether a request of this method, with this path below the route (as
          # it was sent, percent-encoded), passes. A route without a prefix takes
          # no path below it, and no segment may lead out of the prefix: none is
          # empty, `.` or `..` once decoded, or holds a decoded `/` or `\`, as the
          # host runner's relay checks (runner/internal/proxy, `canonical`). A
          # raw octet outside ASCII does not pass: the path is the percent-encoded
          # form, and the Go relay re-escapes such octets, so only another caller
          # sends one. A segment that does not decode does not pass either: a `%`
          # not followed by two hex digits, which the relay's `url.PathUnescape`
          # refuses too, or decoded octets that are not UTF-8, which the relay
          # forwards and only the gateway refuses.
          def allows?(method, path)
            return false unless verbs.include?(method.to_s.upcase)

            path = path.to_s.b
            return false unless path.ascii_only?
            return path.empty? if prefix.nil?
            return false unless path.start_with?(prefix)

            path.split("/", -1).all? do |raw|
              segment = Proxy.decode_segment(raw)
              !segment.nil? && !segment.empty? && %w[. ..].exclude?(segment) && !segment.match?(%r{[/\\]})
            end
          end
        end

        ROUTES = [
          Route.new(name: "mcp", callback: :mcp, verbs: %w[GET POST DELETE], prefix: nil, key: :mcp),
          # The MCP proxy (docs/design/mcp-step-tool-allowlist.md §4.2): `<server id>`
          # below the route, and `<server id>/messages` for a server on the legacy SSE
          # transport. The proxy checks the session key again on every request.
          Route.new(name: "mcp-proxy", callback: :mcp_proxy, verbs: %w[GET POST DELETE], prefix: "", key: :mcp),
          Route.new(name: "agent-credentials", callback: :agent_credential_sync, verbs: %w[POST], prefix: nil, key: :agent),
          Route.new(name: "agent-credentials-refresh", callback: :agent_credential_refresh, verbs: %w[POST], prefix: nil,
                    key: :agent),
          Route.new(name: "git-credentials", callback: :git_credentials, verbs: %w[POST], prefix: nil, key: :git),
          Route.new(name: "azure-git-credentials", callback: :azure_git_credentials, verbs: %w[POST], prefix: nil,
                    key: :azure_git),
          Route.new(name: "cloud-credentials", callback: :cloud_credentials, verbs: %w[POST], prefix: nil, key: :cloud),
          # Stored files on the filesystem storage, which Rails serves under
          # /store without a key: a presigned S3 URL is never rewritten
          # (ContainerAssetUrl), so only these reach the proxy. They carry no
          # session key, so the route needs only a session on the environment,
          # and it passes any path under /store: under the filesystem storage
          # every company's stored files are there. That is safe only because
          # Shrine uses the filesystem storage in development alone
          # (config/initializers/shrine.rb). A deployment that serves stored files
          # from the filesystem (self-hosted, say) must give this route a key
          # check first, or a runner session could read another company's files.
          Route.new(name: "assets", callback: :container_assets, verbs: %w[GET HEAD], prefix: "store/", key: nil),
          # The OTLP collector (`otlp-ingest`, not Rails): the agent's usage and
          # telemetry exports, `v1/metrics`, `v1/logs` and `v1/traces` below the
          # route. They carry no session key header, and this route checks no key.
          # What protects it is `UsageStatisticsService`: it finds the session by
          # the session token the batch names in its resource attributes, and drops
          # the batch unless its `terminal_session_key` matches that token
          # (`UsageStatistics::SessionKey`), as for a hosted session. So the route
          # needs only a session on the environment.
          Route.new(name: "otel", callback: :otel, verbs: %w[POST], prefix: "v1/", key: nil)
        ].index_by(&:name).freeze

        # The module that checks each credential endpoint's key, and names the
        # header it travels in next to `X-Session-Id`: the controllers of those
        # endpoints read the same.
        SESSION_KEYS = {
          agent: Agents::SessionKey, git: GitCredentials::SessionKey,
          azure_git: AzureDevops::GitSessionKey, cloud: CloudAuth::SessionKey
        }.freeze

        module_function

        def route(name)
          ROUTES[name.to_s]
        end

        MALFORMED_ESCAPE = /%(?![0-9A-Fa-f]{2})/

        # One path segment, percent-decoded strictly, as UTF-8. Nil when it does
        # not decode: a `%` not followed by two hex digits, or decoded octets (or
        # raw ones) that are not valid UTF-8. A `+` stays a `+`: in a path it is
        # not a space.
        def decode_segment(raw)
          raw = raw.to_s.b
          return nil if raw.match?(MALFORMED_ESCAPE)

          decoded = raw.gsub(/%([0-9A-Fa-f]{2})/) { Regexp.last_match(1).hex.chr }.force_encoding(Encoding::UTF_8)
          decoded if decoded.valid_encoding?
        end

        # The address a runner session calls a callback on: its proxy's route.
        def local_url(callback, session)
          route = ROUTES.values.find { |candidate| candidate.callback == callback.to_sym }
          raise ArgumentError, "unknown callback #{callback.inspect}" if route.nil?

          "http://#{LOOPBACK}:#{port(session)}/#{route.name}"
        end

        # The session's port of its proxy, which `container.start` sends as
        # `proxy_port`: the sidecar's (`Settings.runners.proxy.port`), or with
        # `network: host` the session's port on the machine.
        def port(session)
          host_network?(session) ? host_port(session) : sidecar_port
        end

        # The sidecar's port, outside the agent image's own ports (IMAGE_PORTS).
        def sidecar_port
          Integer(Settings.runners.proxy.port)
        end

        # With `network: host` the agent shares the machine's network namespace,
        # so the host runner listens on the machine's 127.0.0.1, and every
        # session needs a port of its own there: one in
        # host_port_base...host_port_base + host_port_span, from the session's
        # id. The port has to be known when the strategy builds the container's
        # environment, before the session takes a machine, so it cannot come
        # from the machine.
        def host_port(session)
          settings = Settings.runners.proxy
          Integer(settings.host_port_base) + (session.id % Integer(settings.host_port_span))
        end

        # The agent image's own ports, which the sidecar shares a network
        # namespace with.
        IMAGE_PORTS = [ 7681, 7682, 4040, 4041, 8443, 8888 ].freeze

        # What is wrong with Settings.runners.proxy: one message per broken rule,
        # each naming its variable. config/initializers/required_env.rb refuses
        # to boot on the first. Empty when the settings are usable.
        def settings_problems(settings = Settings.runners.proxy)
          port, base, span = [ settings.port, settings.host_port_base, settings.host_port_span ].map do |value|
            Integer(value, exception: false)
          end
          [
            port_problem(port, settings.port),
            minimum_problem("RUNNER_PROXY_HOST_PORT_BASE", base, settings.host_port_base, 1024),
            minimum_problem("RUNNER_PROXY_HOST_PORT_SPAN", span, settings.host_port_span, 1),
            host_range_problem(base, span),
            host_range_image_ports_problem(base, span)
          ].compact
        end

        def minimum_problem(variable, value, raw, minimum)
          "#{variable} must be at least #{minimum}, not #{raw.inspect}" unless value && value >= minimum
        end

        def port_problem(port, raw)
          return if port && (1024..65_535).cover?(port) && IMAGE_PORTS.exclude?(port)

          "RUNNER_PROXY_PORT must be in 1024..65535 and outside the agent image's own ports " \
            "(#{IMAGE_PORTS.join(', ')}), not #{raw.inspect}"
        end

        def host_range_problem(base, span)
          return if base.nil? || span.nil? || span < 1 || base + span - 1 <= 65_535

          "RUNNER_PROXY_HOST_PORT_BASE + RUNNER_PROXY_HOST_PORT_SPAN - 1 must be at most 65535, not #{base + span - 1}"
        end

        # With `network: host` the agent image's own processes listen on the
        # machine's network namespace too, so no session's port may be one of
        # theirs.
        def host_range_image_ports_problem(base, span)
          return if base.nil? || span.nil? || span < 1

          last = base + span - 1
          taken = IMAGE_PORTS.select { |image_port| (base..last).cover?(image_port) }
          return if taken.empty?

          "RUNNER_PROXY_HOST_PORT_BASE..RUNNER_PROXY_HOST_PORT_BASE + RUNNER_PROXY_HOST_PORT_SPAN - 1 " \
            "(#{base}..#{last}) must not include the agent image's own ports (#{IMAGE_PORTS.join(', ')}), " \
            "but it includes #{taken.sort.join(', ')}"
        end

        # A host-mode session has no network of its own: its services and the proxy
        # are on the machine's 127.0.0.1 (runner-host-mode.md §3.6).
        def host_network?(session)
          runner = session.runner
          return true if HostMode.enabled?(runner)

          Runners::Infrastructure::ConfigSchema.value(runner&.config || {}, "container.network") == "host"
        end

        # The session that holds the environment, when the forwarded request
        # carries that session's own key for the route (DESIGN.md §6.6, step 2).
        # The caller reads the request and passes its values: `session_id` is the
        # `X-Session-Id` header, `key` the value of the route's `key_header`.
        # Nil otherwise: the environment holds no session, the key is missing or
        # wrong, or it is another session's. The internal endpoint checks the key
        # again; this check is what ties it to the machine.
        def holder(route, environment, session_id: nil, key: nil)
          session = environment.current_session
          return nil if session.nil?
          return session if route.key.nil?

          session if key_of?(route.key, session, session_id, key)
        end

        # The header that carries a route's session key, nil for a route without
        # one.
        def key_header(route)
          return nil if route.key.nil?

          route.key == :mcp ? MCP::SessionKey::HEADER : SESSION_KEYS.fetch(route.key)::HEADER
        end

        def key_of?(kind, session, session_id, key)
          return MCP::SessionKey.lookup(key)&.id == session.id if kind == :mcp
          return false unless session_id.to_s == session.id.to_s

          key = key.to_s
          key.present? && SESSION_KEYS.fetch(kind).valid?(session, key)
        end

        # The internal endpoint a route forwards to: the hosted callback address,
        # with the path below the route for a prefix route, and the query.
        def upstream_url(route, path, query)
          base = ContainerRuntime::CallbackUrls.hosted(route.callback).to_s
          base = "http://#{base}" unless base.match?(%r{\Ahttps?://})
          uri = URI.parse(base)
          uri.path = "#{uri.path.chomp('/')}/#{path}" if route.prefix
          uri.query = query.presence
          uri
        end
      end
    end
  end
end
