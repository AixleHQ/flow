# frozen_string_literal: true

module Runners
  module Infrastructure
    module Operations
      # What a session's `container.start` carries (PROTOCOL.md §6.2): the image the runner
      # pulls, the environment, and the runner's `container.*` settings turned into the op's
      # fields. How the call is composed is a detail of the runner, as the payload of
      # `host.start` is (Gateway::HostMode.start_payload); SessionCalls chooses between them.
      module ContainerStart
        # `container.resources.memory` is a Kubernetes quantity on every type (§2.7).
        MEMORY_UNITS = { "" => 1, "k" => 1000, "m" => 1000**2, "g" => 1000**3, "t" => 1000**4,
                         "ki" => 1024, "mi" => 1024**2, "gi" => 1024**3, "ti" => 1024**4 }.freeze

        module_function

        # The image the runner pulls and starts, chosen here and not by the strategy, whose
        # (hosted) image a runner session does not use. In order: the runner's
        # `container.image_override` (`{agent}` in it is the image name of the session's
        # runtime), else `runners.agent_images.<runtime>`, else `runners.agent_image_prefix` +
        # the runtime's image name + `runners.agent_image_tag`. The defaults are the public
        # images, which a customer's machine can pull.
        def image(session)
          config = session.runner&.config || {}
          image_name = AgentRuntime.fetch(session.agent_type).image
          override = setting(config, "container.image_override").presence
          return ConfigSchema.image_reference(override, image_name) if override

          default_image(session.agent_type, image_name)
        end

        # The session's environment: the strategy's variables and the ports of its tunnel.
        def env(session, spec)
          env_hash(spec[:env_vars]).merge(Relay::Tunnel.env_vars(session))
        end

        # `proxy_port` is the session's port of its callback proxy, which the platform alone
        # configures (Gateway::Proxy.port): the sidecar's, or with `network: host`, where there
        # is no sidecar, the host runner's listener's on the machine's 127.0.0.1
        # (PROTOCOL.md §6.2).
        #
        # `tunnel` names the five ports of the session's interactive surfaces
        # (Relay::Tunnel, runner-relay.md §3.3). With `network: host` the image's port
        # variables in `env` come from them, once the platform has turned the tunnel on; a
        # runner that does not know the field ignores it.
        def payload(session, spec)
          config = session.runner&.config || {}
          {
            "image" => image(session),
            "env" => env(session, spec),
            "workspace_volume" => setting(config, "container.workspace_volume"),
            "mounts" => mounts(config),
            "network" => setting(config, "container.network"),
            "pid" => setting(config, "container.pid"),
            "resources" => resources(config, (spec[:host_config] || {}).stringify_keys),
            "privilege_escalation" => spec[:privilege_escalation] == true,
            "proxy_port" => Gateway::Proxy.port(session),
            "tunnel" => { "ports" => Relay::Tunnel.ports(session) }
          }
        end

        def default_image(agent_type, image_name)
          settings = Settings.runners
          configured = settings.agent_images.to_h.transform_keys(&:to_s)[agent_type.to_s]
          return configured.to_s if configured.present?

          name = "#{settings.agent_image_prefix}#{image_name}"
          tag = settings.agent_image_tag.to_s.strip
          tag.present? ? "#{name}:#{tag}" : name
        end

        def env_hash(env_vars)
          Array(env_vars).each_with_object({}) do |entry, env|
            name, value = entry.to_s.split("=", 2)
            env[name] = value.to_s if name.present?
          end
        end

        def setting(config, path) = ConfigSchema.value(config, path)

        # §2.7 `container.*` mounts as the `container.start` mounts of PROTOCOL.md §6.2.
        def mounts(config)
          cache = Array(setting(config, "container.cache_mounts")).map do |mount|
            if mount["name"].present?
              { "type" => "cache", "name" => mount["name"], "target" => mount["target"] }
            else
              { "type" => "bind", "source" => mount["host_path"], "target" => mount["target"], "writable" => true }
            end
          end
          home = setting(config, "container.home_mount")
          home_mount = if home.is_a?(Hash) && home["path"].present?
            [ { "type" => "bind", "source" => home["path"], "target" => home["path"], "writable" => home["writable"] == true } ]
          end
          extra = Array(setting(config, "container.extra_mounts")).map do |mount|
            { "type" => "bind", "source" => mount["source"], "target" => mount["target"], "writable" => mount["writable"] == true }
          end
          socket = if setting(config, "container.docker_socket") && setting(config, "container.allow_privileged_mounts")
            [ { "type" => "bind", "source" => "/var/run/docker.sock", "target" => "/var/run/docker.sock", "writable" => true } ]
          end
          cache + Array(home_mount) + extra + Array(socket)
        end

        # The hosted container's limits (AgentBaseStrategy#build_host_config), or the runner's
        # `container.resources` where it sets them.
        def resources(config, host_config)
          period = host_config["CpuPeriod"].to_f
          resources = {
            "cpus" => (period.positive? ? (host_config["CpuQuota"].to_f / period).round(2) : 0),
            "memory_bytes" => host_config["Memory"].to_i,
            "pids_limit" => host_config["PidsLimit"].to_i
          }
          configured = setting(config, "container.resources") || {}
          resources["cpus"] = configured["cpus"] if configured["cpus"]
          resources["memory_bytes"] = memory_bytes(configured["memory"]) if configured["memory"]
          resources
        end

        # `4Gi`, `512M`.
        def memory_bytes(quantity)
          number, unit = quantity.to_s.match(/\A([0-9]+(?:\.[0-9]+)?)([a-zA-Z]*)\z/)&.captures
          return 0 if number.nil?

          (number.to_f * MEMORY_UNITS.fetch(unit.downcase, 1)).to_i
        end
      end
    end
  end
end
