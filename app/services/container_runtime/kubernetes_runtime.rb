# frozen_string_literal: true

require "kubeclient"
require "json"
require "ostruct"
require "securerandom"
require "shellwords"
require "stringio"
require "tempfile"
require "uri"

module ContainerRuntime
  # Implements BaseRuntime using Kubernetes Pods + Services + IngressRoutes.
  class KubernetesRuntime < BaseRuntime
    DEFAULT_SERVICE_PORTS = [ 7681, 4040 ].freeze
    # The read-only terminal (a second ttyd, `-R`, on a read-only tmux client)
    # that everyone but the session's owner is routed to.
    VIEW_PORT = 7682
    # Images pasted into the owner's terminal (docker/base/watcher).
    UPLOAD_PORT = 4041
    # The MCP proxy's listen port (mcp-proxy/, MCP_PROXY_LISTEN); its pods carry `app: mcp-proxy`.
    MCP_PROXY_PORT = 8080
    DEFAULT_CONTAINER_NAME = "main"
    DEFAULT_WORKSPACE_DIR = "/workspace"
    DEFAULT_TRAEFIK_PORTS = [ 7681, 4040, 8443 ].freeze
    READY_TIMEOUT = 30
    READY_INTERVAL = 1
    HANDSHAKE_STATUS_LINE = %r{\AHTTP/\d(?:\.\d)?\s+(\d{3})}

    RUNTIME_APP_LABEL = "aixle-runtime"
    # Per-session identity label, carrying the pod name (`terminal-<route_token>`
    # for agent sessions). Every object a session owns carries it, which is what
    # makes the set reapable as a unit — and its ABSENCE is what keeps
    # namespace-wide infrastructure (the shared `terminal-auth` middleware, the
    # network policies) out of the sweep.
    CONTAINER_LABEL = "aixle-container"

    # The four object kinds a session owns, in deletion order: routing first, so
    # traffic stops being aimed at a backend that is about to disappear, then the
    # Service, then whatever pod is left. #list_session_resources returns them in
    # this order and callers may delete front to back.
    SESSION_RESOURCE_KINDS = [
      [ "IngressRoute", "ingressroutes", :traefik ],
      [ "Middleware",   "middlewares",   :traefik ],
      [ "Service",      "services",      :core ],
      [ "Pod",          "pods",          :core ]
    ].freeze

    # Cluster-wide selector for "objects belonging to one agent session".
    # `aixle-container` is a presence check — every session object sets it, no
    # shared object does.
    SESSION_RESOURCE_SELECTOR = "app=#{RUNTIME_APP_LABEL},#{CONTAINER_LABEL}"

    # Headers Traefik takes from the ws_auth answer instead of the browser's
    # request. Cookie and Authorization are listed so the pod never receives the
    # viewer's Rails session: Traefik deletes every matching request header and
    # re-adds only what ws_auth returned (Api::V1::Internal::WsAuthController).
    TERMINAL_AUTH_RESPONSE_HEADERS_REGEX = "^(X-.*|Cookie|Authorization)$"
    # The cookies the gate may hand the browser on the sandbox host: the pass
    # (ContainerTicket) traded for the one-time ticket in a container URL, and the
    # IDE's own token, which replaces the copy OpenVSCode sets.
    TERMINAL_AUTH_RESPONSE_COOKIES = [ ContainerTicket::COOKIE, "vscode-tkn" ].freeze

    # Retrying a POST is safe here: a create whose answer was lost may already
    # have been applied, and the next attempt then gets the 409 that
    # #create_or_find_identical verifies.
    CREATE_ATTEMPTS = 3
    EXEC_TIMEOUT_SECONDS = 30
    WRITE_ATTEMPTS = 2
    EXTRACT = [ "/bin/sh", "-c", "tar -xf - -C /" ].freeze
    # stdin is read to its end on a refusal too: closing it early can break the connection
    # before the exit status and the reason come back.
    EXTRACT_AND_RENAME = <<~'SH'.strip.freeze
      if [ -d "$3" ]; then cat >/dev/null; echo "$3 is a directory" >&2; exit 1; fi
      mkdir -p "$1" && tar -xf - -C "$1" && mv -f "$1/$2" "$3" || { code=$?; cat >/dev/null; rm -f "$1/$2"; exit "$code"; }
    SH
    # Kubeclient raises a timeout or a broken connection as an HttpError without
    # a status, which reads as 0.
    TRANSIENT_API_STATUSES = [ 0, 429, 500, 502, 503, 504 ].freeze
    # Net::HTTP raises these unwrapped, so they never become an HttpError.
    TRANSIENT_CONNECTION_ERRORS = [ Errno::ECONNREFUSED, Errno::ECONNRESET ].freeze
    # Kubeclient waits 60 s for a connection by default, and it opens one per
    # request. A connection that will be made at all is made in milliseconds, so
    # one lost in the network must cost a call seconds, not the whole minute.
    API_TIMEOUTS = { open: 5 }.freeze
    # A read that starting a session or waiting for a container depends on is
    # repeated on a transient error: one connection lost in the network says
    # nothing about the object read, and the next attempt gets through.
    READ_ATTEMPTS = 3

    # -- Lifecycle ------------------------------------------------------------

    def initialize(traefik_client: nil)
      super()
      @traefik_client = traefik_client if traefik_client
    end

    def pull_image(image)
      raise ArgumentError, "image is required" if image.blank?

      Rails.logger.info("[KubernetesRuntime] Pull image is a no-op: #{image}")
      { status: :skipped, image: image, duration_seconds: 0 }
    end

    def session_identity(session)
      "#{namespace_for(project_id: session.project_id, user_id: session.user_id)}/terminal-#{session.route_token}"
    end

    def cleanup_session(id, failed: false)
      handle = session_locator(id)
      session_objects(handle).each do |_kind, plural, client_key, object|
        metadata = object.metadata
        # UID precondition prevents deleting a replacement after the GET.
        kube_client(client_key).delete_entity(plural, metadata.name, handle.namespace,
          delete_options: { preconditions: { uid: metadata.uid } })
      rescue Kubeclient::ResourceNotFoundError
        next
      end
    end

    def session_absent?(id)
      session_objects(session_locator(id)).empty?
    end

    def transient_error?(error)
      case error
      when Kubeclient::HttpError then TRANSIENT_API_STATUSES.include?(error.error_code.to_i)
      when *TRANSIENT_CONNECTION_ERRORS then true
      else false
      end
    end

    # Deleting and confirming absence need a namespace/name pair and nothing
    # else. #resolve_handle would additionally infer service ports, which costs
    # a Pod GET per call — on a path the reconciler walks every minute for every
    # unreleased reservation.
    def session_locator(id)
      return id if id.respond_to?(:pod_name) && id.respond_to?(:namespace)

      raw = id.to_s
      return resolve_handle(id) unless raw.match?(%r{\A[^/\s]+/[^/\s]+\z})

      namespace, pod_name = raw.split("/", 2)
      OpenStruct.new(pod_name: sanitize_name(pod_name), namespace: namespace)
    end

    def session_objects(handle)
      SESSION_RESOURCE_KINDS.flat_map do |kind, plural, client_key|
        raw = kube_client(client_key).get_entities(kind, plural, namespace: handle.namespace,
          label_selector: "app=#{RUNTIME_APP_LABEL},#{CONTAINER_LABEL}=#{handle.pod_name}", as: :raw)
        JSON.parse(raw.to_s).fetch("items").map do |item|
          [ kind, plural, client_key, Kubeclient::Resource.new(item) ]
        end
      end
    end

    def create_container(spec)
      handle = build_handle(spec)
      ensure_runtime_namespace_resources(handle, spec[:namespace_context])
      pod = build_pod(spec, handle)

      begin
        create_or_verify(core_client, "Pod", "pods", pod)
      rescue Kubeclient::HttpError => e
        if e.error_code.to_i == 403 && e.message.match?(/exceeded quota/i)
          raise CapacityError.new(e.message, reason: "namespace_quota")
        end
        raise
      end
      Rails.logger.info("[KubernetesRuntime] Pod created: #{handle.pod_name}")

      handle
    end

    def start_container(id)
      handle = resolve_handle(id)

      if handle.service_ports.any?
        create_service(handle)
        if handle.route_token.present?
          ensure_terminal_auth_middleware(handle.namespace)
          create_middlewares(handle)
          create_ingressroute(handle)
        end
      end

      handle
    end

    # -- Execution ------------------------------------------------------------

    def exec(id, cmd, opts = {})
      handle = resolve_handle(id)
      stdout, stderr, exit_code = exec_via_websocket(handle, cmd, opts)

      stdout_lines = stdout.empty? ? [] : stdout.split("\n").map { |line| "#{line}\n" }
      stderr_lines = stderr.empty? ? [] : stderr.split("\n").map { |line| "#{line}\n" }

      [ stdout_lines, stderr_lines, exit_code ]
    end

    # See BaseRuntime#exec!. A pod that no longer exists answers the exec
    # upgrade with a non-101 status (404 for a deleted pod); that surfaces as
    # ContainerUnreachableError instead of a generic [[], [], 1].
    def exec!(id, cmd, opts = {})
      exec(id, cmd, opts.merge(raise_on_unreachable: true))
    end

    # -- File I/O -------------------------------------------------------------

    def write_file(id, path, content, mode: 0o644, uid: 0, gid: 0)
      return false if path.blank?

      handle = resolve_handle(id)
      exit_code, stderr = tar_write(handle, path, content, command: EXTRACT, mode: mode, uid: uid, gid: gid)
      return true if exit_code.zero?

      log_refused_write(handle, path, exit_code, stderr)
      false
    rescue StandardError => e
      raise if Temporalio::Error.canceled?(e)

      Rails.logger.warn("[KubernetesRuntime] write_file failed for #{path}: #{e.message}")
      false
    end

    # An exec that stalled or lost its connection is tried once more. Its tar may still be
    # running with only part of the archive, so each attempt extracts under a name of its
    # own and renames it once whole. A tar that answered is not repeated.
    def write_file!(id, path, content, mode: 0o644, uid: 0, gid: 0, timeout: EXEC_TIMEOUT_SECONDS)
      raise WriteFileError.new(path: path, reason: "no path given") if path.blank?

      handle = resolve_handle(id)
      attempt = 1
      begin
        target = "/#{normalize_tar_path(path)}"
        staged = ".aixle-#{SecureRandom.hex(8)}"
        command = [ "/bin/sh", "-c", EXTRACT_AND_RENAME, "sh", File.dirname(target), staged, target ]
        exit_code, stderr = tar_write(handle, staged, content, command: command, mode: mode, uid: uid, gid: gid,
                                      timeout: timeout, require_status: true)
      rescue ExecTimeoutError, ExecConnectionError, ContainerUnreachableError => e
        Rails.logger.warn("[KubernetesRuntime] write_file #{path} into #{handle.namespace}/#{handle.pod_name} " \
                          "failed, attempt #{attempt} of #{WRITE_ATTEMPTS}: #{e.message}")
        raise WriteFileError.new(path: path, reason: "#{e.message} (#{attempt} attempts)") if attempt >= WRITE_ATTEMPTS

        sleep api_retry_interval
        attempt += 1
        retry
      end
      return true if exit_code.zero?

      log_refused_write(handle, path, exit_code, stderr)
      raise WriteFileError.new(path: path, exit_code: exit_code, reason: stderr)
    rescue WriteFileError
      raise
    rescue StandardError => e
      raise if Temporalio::Error.canceled?(e)

      raise WriteFileError.new(path: path, reason: e.message)
    end

    def read_file(id, path)
      return nil if path.blank?

      tar_content = copy_from(id, path)
      return nil if tar_content.blank?

      extract_from_tar(tar_content, File.basename(path))
    rescue StandardError => e
      Rails.logger.warn("[KubernetesRuntime] read_file failed for #{path}: #{e.message}")
      nil
    end

    # -- Lifecycle (cont.) ----------------------------------------------------

    def stop_container(id, _timeout = nil, _options = {})
      handle = resolve_handle(id)
      core_client.delete_pod(handle.pod_name, handle.namespace)
    end

    def remove_container(id, _options = {})
      handle = resolve_handle(id)

      delete_ingressroute(handle)
      delete_middlewares(handle)
      delete_service(handle)
      delete_pod(handle)
    end

    def remove_image(_image)
      # No-op — images are managed by the Kubernetes node runtime.
    end

    def wait_for_ready(id, ports = [])
      handle = resolve_handle(id)
      wait_for_pod_ready(handle)

      verify_resources(handle, ports)

      if ports.present?
        wait_for_ports(handle, ports)
      end

      wait_for_traefik_route(handle) if handle.route_token.present?

      true
    end

    # -- Introspection --------------------------------------------------------

    def resolve_container(container_id)
      resolve_handle(container_id)
    end

    def container_identifier(container)
      return nil if container.blank?
      return container if container.is_a?(String)

      if container.respond_to?(:pod_name)
        namespace = container.respond_to?(:namespace) ? container.namespace : nil
        pod_name = container.pod_name
        return "#{namespace}/#{pod_name}" if namespace.present? && pod_name.present?
        return pod_name
      end

      if container.respond_to?(:id)
        id = container.id
        return id[0..11] if id.is_a?(String) && id.present?
      end

      container.to_s
    end

    # Pods are created with `restartPolicy: Never` (see #build_pod), so a container
    # that dies is NOT restarted: the pod leaves the Running phase and stays around
    # as Succeeded/Failed. When the node itself dies the pod object is eventually
    # garbage-collected instead and the lookup 404s. Both mean the agent is gone.
    #
    # Pending is deliberately :starting — a pod waiting on scheduling or an image
    # pull has simply not run yet.
    WAIT_POLL = 1

    # The kubelet retries a failed pull with backoff and keeps the pod Pending
    # meanwhile, so a tool whose image does not exist or cannot be read would
    # wait out its whole timeout and then report a timeout. A registry blip
    # still gets IMAGE_PULL_GRACE seconds of the kubelet's own retries; a name
    # that can never resolve fails at once, as Docker fails it at pull_image.
    IMAGE_PULL_RETRYING = %w[ErrImagePull ImagePullBackOff].freeze
    IMAGE_PULL_HOPELESS = %w[InvalidImageName ErrImageNeverPull].freeze
    IMAGE_PULL_GRACE = 60

    # The main container's waiting reasons while the kubelet pulls its image or runs init
    # containers. A node's first pull of an agent image (about 2 GB) can take longer than
    # a pod needs to turn Ready afterwards, so #wait_for_pod_ready gives that time its own
    # budget (image_pull_timeout) and starts ready_timeout once the container exists.
    IMAGE_PULLING = %w[ContainerCreating PodInitializing].freeze

    # The main container's exit code once it has terminated. A pod that is gone
    # (stopped and deleted mid-wait) answers -1, the way a killed Docker
    # container reports no clean exit.
    def wait_container(id, timeout = nil)
      handle = resolve_handle(id)
      deadline = Time.current + (timeout || 1800)

      loop do
        pod = read_with_retry { core_client.get_pod(handle.pod_name, handle.namespace) }
        code = terminated_exit_code(pod, handle)
        return { "StatusCode" => code } unless code.nil?

        raise_if_image_unpullable(pod, handle)
        raise WaitTimeout, "still running after #{timeout}s" if Time.current >= deadline

        sleep(WAIT_POLL)
      end
    rescue Kubeclient::ResourceNotFoundError
      { "StatusCode" => -1 }
    end

    # Kubernetes keeps one stream per container; it cannot separate stderr, so
    # everything is reported as stdout.
    def container_logs(id, _opts = {})
      handle = resolve_handle(id)
      log = core_client.get_pod_log(handle.pod_name, handle.namespace,
                                    container: handle.container_name || DEFAULT_CONTAINER_NAME)
      { stdout: log.to_s, stderr: "" }
    rescue Kubeclient::ResourceNotFoundError
      { stdout: "", stderr: "" }
    end

    def container_status(id)
      handle = resolve_handle(id)
      pod = core_client.get_pod(handle.pod_name, handle.namespace)

      case pod&.status&.phase.to_s
      when "Running" then :running
      when "Pending" then :starting
      when "Succeeded", "Failed" then :terminated
      else :unknown
      end
    rescue Kubeclient::ResourceNotFoundError
      :missing
    rescue StandardError => e
      Rails.logger.warn("[KubernetesRuntime] container_status failed for #{id}: #{e.message}")
      :unknown
    end

    def container_termination(id)
      handle = resolve_handle(id)
      pod = core_client.get_pod(handle.pod_name, handle.namespace)
      return nil if %w[Running Pending].include?(pod&.status&.phase.to_s)

      status = main_container_status(pod, handle)
      terminated = status&.state&.terminated || status&.lastState&.terminated
      {
        # An eviction is decided for the pod: its container only reports that it was
        # stopped, and the reason and the kubelet's explanation sit on the pod.
        reason: pod.status.reason.presence || terminated&.reason.presence,
        exit_code: terminated&.exitCode&.to_i,
        message: pod.status.message.presence || terminated&.message.presence,
        memory_limit: main_container_spec(pod, handle)&.resources&.limits&.memory
      }.compact
    rescue Kubeclient::ResourceNotFoundError
      nil
    rescue StandardError => e
      Rails.logger.warn("[KubernetesRuntime] container_termination failed for #{id}: #{e.message}")
      nil
    end

    # -- Garbage collection ---------------------------------------------------

    # Every session-scoped object in the cluster, in deletion order.
    #
    # Cluster-wide on purpose: sessions live in per-project/per-user namespaces
    # (`aixle-prod-project-27`) whose set is not knowable from the database once
    # the owning rows are gone, so the label selector is the enumeration. This
    # needs list/delete on pods, services, ingressroutes and middlewares at
    # CLUSTER scope in the runtime's RBAC — the same ClusterRole that already
    # grants namespace creation.
    #
    # A listing failure is logged and answered with an empty list for that kind:
    # the sweeper's job is to delete garbage, and "I could not see" must never
    # be read as "there is none of it left alive".
    def list_session_resources(strict: false)
      SESSION_RESOURCE_KINDS.flat_map do |kind, plural, client_key|
        list_session_objects(kind, plural, client_key, strict: strict)
      end
    end

    def delete_session_resource(resource)
      return false if resource.blank? || resource.name.blank?

      entry = SESSION_RESOURCE_KINDS.find { |kind, _plural, _client| kind == resource.kind }
      return false if entry.nil?

      _kind, plural, client_key = entry
      kube_client(client_key).delete_entity(plural, resource.name, resource.namespace)
      true
    rescue Kubeclient::ResourceNotFoundError
      # Already gone — the goal state, not a failure.
      true
    rescue StandardError => e
      Rails.logger.warn("[KubernetesRuntime] Failed to delete #{resource}: #{e.message}")
      false
    end

    # A session start repairs only its own namespace's middleware, so without this
    # a namespace whose sessions keep running would keep a stale one.
    def reconcile_terminal_auth_middlewares
      middlewares = read_with_retry do
        traefik_client.get_entities(
          "Middleware", "middlewares",
          field_selector: "metadata.name=#{traefik_auth_middleware}",
          label_selector: "aixle.com/runtime-origin=#{runtime_namespace}"
        )
      end
      stale = middlewares.reject { |middleware| current_terminal_auth_middleware?(middleware) }

      failed = stale.count do |middleware|
        repair_terminal_auth_middleware(middleware.metadata.namespace)
        false
      rescue StandardError => e
        Rails.logger.warn("[KubernetesRuntime] Failed to repair #{traefik_auth_middleware} in #{middleware.metadata.namespace}: #{e.message}")
        true
      end

      { checked: middlewares.size, repaired: stale.size - failed, failed: failed }
    end

    private

    def list_session_objects(kind, plural, client_key, strict: false)
      body = kube_client(client_key).get_entities(
        kind, plural,
        label_selector: SESSION_RESOURCE_SELECTOR,
        as: :raw
      )

      items = JSON.parse(body.to_s)["items"]
      Array(items).filter_map { |item| build_session_resource(kind, item) }
    rescue StandardError => e
      raise if strict
      Rails.logger.warn("[KubernetesRuntime] Failed to list #{kind} objects: #{e.message}")
      []
    end

    def build_session_resource(kind, item)
      metadata = item["metadata"] || {}
      name = metadata["name"]
      return nil if name.blank?

      pod_name = (metadata["labels"] || {})[CONTAINER_LABEL]

      SessionResource.new(
        kind: kind,
        name: name,
        namespace: metadata["namespace"],
        # nil for anything that is not an agent session (an internal-tool pod,
        # say). A nil token is an unprovable owner, and the sweeper keeps those.
        route_token: extract_route_token(pod_name),
        created_at: parse_kube_timestamp(metadata["creationTimestamp"])
      )
    end

    def parse_kube_timestamp(value)
      return nil if value.blank?

      Time.zone.parse(value.to_s)
    rescue ArgumentError, TypeError
      nil
    end

    def kube_client(client_key)
      client_key == :traefik ? traefik_client : core_client
    end

    def copy_from(id, path)
      return "" if path.blank?

      handle = resolve_handle(id)
      normalized = normalize_tar_path(path)
      return "" if normalized.blank?

      output = Tempfile.new("aixle-tar-read")
      output.binmode
      cmd = [ "/bin/sh", "-c", "tar -cf - -C / #{Shellwords.escape(normalized)}" ]
      _stdout, _stderr, exit_code = exec_via_websocket(handle, cmd, stdout_io: output, binary: true)

      return "" unless exit_code.to_i.zero?

      output.rewind
      output.read
    ensure
      output&.close!
    end

    def resolve_handle(id)
      return id if id.respond_to?(:pod_name) && id.respond_to?(:namespace)

      reference = extract_handle_reference(id)
      build_runtime_handle(
        pod_name: reference[:pod_name],
        namespace: reference[:namespace],
        route_token: reference[:route_token],
        service_ports: reference[:service_ports]
      )
    end

    def extract_handle_reference(id)
      if id.is_a?(Hash)
        pod_name = id[:pod_name] || id["pod_name"] || id[:id] || id["id"]
        namespace = id[:namespace] || id["namespace"]
        return build_handle_reference(pod_name, namespace: namespace, service_ports: id[:service_ports] || id["service_ports"])
      end

      if id.respond_to?(:pod_name)
        namespace = id.respond_to?(:namespace) ? id.namespace : nil
        service_ports = id.respond_to?(:service_ports) ? id.service_ports : nil
        return build_handle_reference(id.pod_name, namespace: namespace, service_ports: service_ports)
      end

      raw = id.to_s
      pod_name = raw[/pod_name=\"([^\"]+)\"/, 1] || raw
      namespace = raw[/namespace=\"([^\"]+)\"/, 1]

      if namespace.blank? && raw.match?(%r{\A[^/\s]+/[^/\s]+\z})
        namespace, pod_name = raw.split("/", 2)
      end

      build_handle_reference(pod_name, namespace: namespace)
    end

    def build_handle_reference(identifier, namespace: nil, service_ports: nil)
      pod_name = sanitize_name(identifier)
      route_token = extract_route_token(pod_name)

      {
        pod_name: pod_name,
        namespace: namespace.presence || runtime_namespace,
        route_token: route_token,
        service_ports: Array(service_ports).presence || infer_service_ports(pod_name, namespace, route_token)
      }
    end

    def infer_service_ports(pod_name, namespace, route_token)
      ports = pod_service_ports(pod_name, namespace)
      return ports if ports.any?

      route_token.present? ? DEFAULT_SERVICE_PORTS : []
    end

    def pod_service_ports(pod_name, namespace)
      pod = read_with_retry { core_client.get_pod(pod_name, namespace.presence || runtime_namespace) }
      containers = pod&.spec&.containers || []
      container = containers.find { |c| c.name == DEFAULT_CONTAINER_NAME } || containers.first
      return [] unless container.respond_to?(:ports)

      Array(container.ports).map { |port| port.containerPort.to_i }.select(&:positive?).uniq
    rescue StandardError
      []
    end

    def build_handle(spec)
      container_name = spec[:container_name]
      route_token = extract_route_token(container_name)
      pod_name = sanitize_name(container_name || "aixle-#{SecureRandom.hex(6)}")
      service_ports = extract_ports(spec[:exposed_ports])
      namespace = namespace_for(spec[:namespace_context])

      build_runtime_handle(
        pod_name: pod_name,
        namespace: namespace,
        route_token: route_token,
        service_ports: service_ports
      )
    end

    def build_runtime_handle(pod_name:, namespace:, route_token:, service_ports:)
      OpenStruct.new(
        pod_name: pod_name,
        namespace: namespace.presence || runtime_namespace,
        container_name: DEFAULT_CONTAINER_NAME,
        service_name: pod_name,
        ingress_name: "#{pod_name}-ingress",
        middleware_names: [ "#{pod_name}-tty-strip", "#{pod_name}-fs-strip", "#{pod_name}-view-strip", "#{pod_name}-upload-strip",
                            "#{pod_name}-cors", "#{pod_name}-ide-compress" ],
        route_token: route_token,
        service_ports: service_ports
      )
    end

    def build_pod(spec, handle)
      env_vars = build_env_vars(spec[:env_vars])

      container = {
        name: handle.container_name,
        image: spec[:image],
        imagePullPolicy: image_pull_policy_for(spec[:image]),
        env: env_vars,
        command: spec[:cmd],
        workingDir: spec[:working_dir],
        resources: container_resources(spec),
        securityContext: agent_security_context(spec)
      }

      ports = handle.service_ports
      container[:ports] = ports.map { |port| { containerPort: port } } if ports.any?

      labels = session_labels(handle)
      pod_spec = {
        automountServiceAccountToken: false,
        enableServiceLinks: false,
        restartPolicy: "Never",
        containers: [ container ]
      }

      configured_pull_secrets = agents_image_pull_secrets
      if configured_pull_secrets.any?
        pod_spec[:imagePullSecrets] = configured_pull_secrets.map { |name| { name: name } }
      end

      apply_agents_node_pool(pod_spec)

      Kubeclient::Resource.new(
        apiVersion: "v1",
        kind: "Pod",
        metadata: {
          name: handle.pod_name,
          namespace: handle.namespace,
          labels: labels
        },
        spec: pod_spec
      )
    end

    def create_or_verify(client, kind, plural, resource)
      retry_transient(CREATE_ATTEMPTS) { create_or_find_identical(client, kind, plural, resource) }
    end

    def read_with_retry(&)
      retry_transient(READ_ATTEMPTS, &)
    end

    def retry_transient(attempts)
      attempt = 1
      begin
        yield
      rescue Kubeclient::HttpError, *TRANSIENT_CONNECTION_ERRORS => e
        raise unless attempt < attempts && transient_error?(e)

        Rails.logger.warn("[KubernetesRuntime] Kubernetes API call failed, attempt #{attempt} of #{attempts}: #{e.message}")
        sleep api_retry_interval * attempt
        attempt += 1
        retry
      end
    end

    def create_or_find_identical(client, kind, plural, resource)
      case kind
      when "Service" then client.create_service(resource)
      when "Pod" then client.create_pod(resource)
      else client.create_entity(kind, plural, resource)
      end
    rescue Kubeclient::HttpError => e
      raise unless e.error_code.to_i == 409
      existing = client.get_entity(plural, resource.metadata.name, resource.metadata.namespace)
      raise "Runtime resource identity conflict" unless existing.metadata.labels.to_h == resource.metadata.labels.to_h
      if kind == "Pod" && existing.spec.containers.map(&:image) != resource.spec.containers.map(&:image)
        raise "Runtime image identity conflict"
      end
      existing
    end

    def create_service(handle)
      ports = handle.service_ports.map do |port|
        {
          name: "port-#{port}",
          port: port,
          targetPort: port,
          protocol: "TCP"
        }
      end

      service = Kubeclient::Resource.new(
        apiVersion: "v1",
        kind: "Service",
        metadata: {
          name: handle.service_name,
          namespace: handle.namespace,
          labels: session_labels(handle)
        },
        spec: {
          # Deliberately narrower than the metadata labels: the selector must
          # keep matching pods created by older builds, so it stays the two
          # identity labels and never grows.
          selector: pod_selector_labels(handle),
          ports: ports
        }
      )

      create_or_verify(core_client, "Service", "services", service)
      Rails.logger.info("[KubernetesRuntime] Service created: #{handle.service_name}")
    end

    def create_middlewares(handle)
      return if handle.route_token.blank?

      %w[tty fs view upload].each do |surface|
        strip = build_strip_middleware(handle, surface, "/t/#{handle.route_token}/#{surface}")
        create_or_verify(traefik_client, "Middleware", "middlewares", strip)
      end
      create_or_verify(traefik_client, "Middleware", "middlewares", build_cors_middleware(handle))
      create_or_verify(traefik_client, "Middleware", "middlewares", build_ide_compress_middleware(handle))
    end

    def create_ingressroute(handle)
      ingress = Kubeclient::Resource.new(
        apiVersion: "traefik.io/v1alpha1",
        kind: "IngressRoute",
        metadata: {
          name: handle.ingress_name,
          namespace: handle.namespace,
          labels: session_labels(handle)
        },
        spec: {
          entryPoints: [ traefik_entrypoint ],
          tls: {},
          routes: [
            build_route(handle, "tty", 7681, [ traefik_auth_middleware, "#{handle.pod_name}-tty-strip" ]),
            build_route(handle, "fs", 4040, [ "#{handle.pod_name}-cors", traefik_auth_middleware, "#{handle.pod_name}-fs-strip" ]),
            build_route(handle, "ide", 8443, [ traefik_auth_middleware, "#{handle.pod_name}-ide-compress" ]),
            build_route(handle, "view", VIEW_PORT, [ traefik_auth_middleware, "#{handle.pod_name}-view-strip" ]),
            build_route(handle, "upload", UPLOAD_PORT, [ "#{handle.pod_name}-cors", traefik_auth_middleware, "#{handle.pod_name}-upload-strip" ])
          ]
        }
      )

      create_or_verify(traefik_client, "IngressRoute", "ingressroutes", ingress)
      Rails.logger.info("[KubernetesRuntime] IngressRoute created: #{handle.ingress_name}")
    end

    def delete_ingressroute(handle)
      traefik_client.delete_entity("ingressroutes", handle.ingress_name, handle.namespace)
    end

    # A session created before one of these existed simply does not have it.
    def delete_middlewares(handle)
      handle.middleware_names.each do |name|
        traefik_client.delete_entity("middlewares", name, handle.namespace)
      rescue Kubeclient::ResourceNotFoundError
        next
      end
    end

    def delete_service(handle)
      core_client.delete_service(handle.service_name, handle.namespace)
    end

    def delete_pod(handle)
      core_client.delete_pod(handle.pod_name, handle.namespace)
    end

    def wait_for_pod_ready(handle)
      start_time = Time.current
      created_at = start_time

      loop do
        pod = read_with_retry { core_client.get_pod(handle.pod_name, handle.namespace) }
        return true if pod_ready?(pod)

        raise_if_image_unpullable(pod, handle)
        waiting = main_container_status(pod, handle)&.state&.waiting
        now = Time.current
        if IMAGE_PULLING.include?(waiting&.reason) || IMAGE_PULL_RETRYING.include?(waiting&.reason)
          created_at = now
          if now - start_time > image_pull_timeout
            raise "Pod failed to start within #{image_pull_timeout}s (#{waiting_summary(waiting)})"
          end
        elsif now - created_at > ready_timeout
          conditions = Array(pod.status&.conditions)
          if conditions.any? { |c| c.type == "PodScheduled" && c.reason == "Unschedulable" }
            raise CapacityError, "Waiting for cluster capacity"
          end
          detail = waiting&.reason.present? ? " (#{waiting_summary(waiting)})" : ""
          raise "Pod failed to start within #{ready_timeout}s#{detail}"
        end

        sleep ready_interval
      end
    end

    def waiting_summary(waiting)
      [ waiting.reason, waiting.message.to_s.truncate(200).presence ].compact.join(": ")
    end

    def pod_ready?(pod)
      return false unless pod&.status

      return false unless pod.status.phase == "Running"

      conditions = pod.status.conditions || []
      ready = conditions.find { |c| c.type == "Ready" }
      ready&.status == "True"
    end

    def port_open?(handle, port)
      hex_port = port.to_s(16).upcase.rjust(4, "0")
      cmd = [ "sh", "-c", "cat /proc/net/tcp /proc/net/tcp6 2>/dev/null | grep -q ':#{hex_port} ' && echo 'open'" ]
      stdout_lines, _stderr_lines, exit_code = exec(handle, cmd)
      exit_code.to_i.zero? && stdout_lines.join.include?("open")
    end

    # → [exit_code, stderr]
    def tar_write(handle, path, content, command:, mode:, uid:, gid:, timeout: EXEC_TIMEOUT_SECONDS,
                  require_status: false)
      tar_io = build_tar_stream(path, content.to_s, mode: mode, uid: uid, gid: gid)
      _stdout, stderr, exit_code = exec_via_websocket(
        handle,
        command,
        stdin_io: tar_io,
        binary: true,
        close_stdin_on_eof: true,
        timeout: timeout,
        raise_on_timeout: true,
        raise_on_connection_error: true,
        raise_on_unreachable: true,
        require_status: require_status
      )
      # The binary stream's bytes cannot be joined to a non-ASCII path in a message.
      [ exit_code.to_i, stderr.to_s.dup.force_encoding(Encoding::UTF_8) ]
    ensure
      tar_io&.close!
    end

    def log_refused_write(handle, path, exit_code, stderr)
      Rails.logger.warn("[KubernetesRuntime] write_file #{path} into #{handle.namespace}/#{handle.pod_name} " \
                        "exited #{exit_code}: #{stderr.scrub.strip.truncate(300)}")
    end

    def exec_via_websocket(handle, cmd, opts)
      params = build_exec_params(handle, cmd, opts)
      url = build_exec_url(handle, params)
      headers = websocket_headers(close_stdin: opts[:close_stdin_on_eof])
      timeout = opts[:timeout].to_i
      timeout = EXEC_TIMEOUT_SECONDS if timeout <= 0

      stdout_io = opts[:stdout_io]
      stderr_io = opts[:stderr_io]
      stdin_io = opts[:stdin_io]
      binary = opts[:binary]
      close_stdin_on_eof = opts[:close_stdin_on_eof]

      stdout = +""
      stderr = +""
      exit_code = 0
      failure = nil
      status_received = false
      done = false
      error = nil
      error_reported = false
      unreachable = nil
      timed_out = false
      mutex = Mutex.new
      cv = ConditionVariable.new
      ws_state = { closed: false }
      runtime = self

      exit_code_parser = method(:exit_code_from_status_payload)
      failure_parser = method(:failure_without_exit_code)

      # Register the callbacks inside the connect block: it yields the client
      # *before* the socket opens and the reader thread starts. Registering them
      # on the returned client instead is a race the API server wins whenever it
      # answers fast — the :error/:close events then land on a client with no
      # listeners and the exec sits until its timeout expires.
      ws = ExecWebsocket.connect(url.to_s, headers: headers) do |client|
        client.on(:open) do
          next unless stdin_io

          Thread.new do
            begin
              stdin_io.rewind if stdin_io.respond_to?(:rewind)
              while (chunk = stdin_io.read(16_384))
                break if runtime.send(:websocket_closed?, client, ws_state)
                client.send([ 0 ].pack("C") + chunk)
              end
              if close_stdin_on_eof && !runtime.send(:websocket_closed?, client, ws_state)
                # Kubernetes exec protocol v5 can close an individual stream
                # without tearing down the websocket. Channel 255 is the
                # stream-close control channel; its payload names stdin (0).
                # Keep reading after this frame so the process can finish and
                # channel 3 can report its real exit status.
                client.send([ 255, 0 ].pack("C*"))
              end
            rescue StandardError => e
              mutex.synchronize do
                error = e
                exit_code = 1
                done = true
                cv.broadcast
              end
            end
          end
        end

        client.on(:message) do |msg|
          data = msg.data.to_s
          next if data.empty?

          channel = data.getbyte(0)
          payload = data.byteslice(1, data.bytesize - 1)
          payload.force_encoding(binary ? Encoding::BINARY : Encoding::UTF_8)

          case channel
          when 1
            if stdout_io
              stdout_io.write(payload)
            else
              stdout << payload
            end
          when 2
            if stderr_io
              stderr_io.write(payload)
            else
              stderr << payload
            end
          when 3
            mutex.synchronize do
              exit_code = exit_code_parser.call(payload)
              failure = failure_parser.call(payload)
              status_received = true
              done = true
              cv.broadcast
            end
          end
        end

        # Only the first error counts, and none once the command's exit status is
        # in: a connection that drops after the Status lost nothing.
        client.on(:error) do |msg|
          first_error = mutex.synchronize do
            if error_reported || status_received || runtime.send(:websocket_closed?, client, ws_state)
              false
            else
              error_reported = true
              error = msg
              exit_code = 1
              done = true
              unreachable = runtime.send(:build_unreachable_error, handle, client) if runtime.send(:handshake_error?, msg)
              cv.broadcast
              true
            end
          end
          next unless first_error

          if unreachable
            Rails.logger.warn("[KubernetesRuntime] WebSocket handshake failed: #{unreachable.message}")
          else
            Rails.logger.warn("[KubernetesRuntime] WebSocket error: #{msg.inspect}")
          end

          # The mutex must already be released: closing emits :close, whose
          # handler takes it.
          begin
            client.close
          rescue StandardError
            nil
          end
        end

        client.on(:close) do |_msg|
          mutex.synchronize do
            ws_state[:closed] = true
            done = true
            cv.broadcast
          end
        end
      end

      mutex.synchronize do
        cv.wait(mutex, timeout) unless done
        unless done
          timed_out = true
          exit_code = 1
          error = "exec timeout after #{timeout}s"
        end
      end

      begin
        ws.close if !websocket_closed?(ws, ws_state)
      rescue StandardError => e
        raise if Temporalio::Error.canceled?(e)

        Rails.logger.warn("[KubernetesRuntime] Failed to close WebSocket: #{e.message}")
      end

      if timed_out && opts[:raise_on_timeout]
        raise ExecTimeoutError, "exec timed out after #{timeout}s"
      elsif failure
        Rails.logger.warn("[KubernetesRuntime] Exec failed without an exit code: #{failure}")
        raise ExecConnectionError, failure if opts[:require_status]
      elsif unreachable
        raise unreachable
      elsif error.is_a?(StandardError)
        raise error
      elsif error
        Rails.logger.warn("[KubernetesRuntime] Exec error: #{error}")
      elsif !status_received
        # v4 and v5 exec both send a Status on channel 3 before closing, Success
        # included, so a close without one is a cut stream, not a finished command.
        # Except to a caller that passes `require_status`, it still reports exit 0
        # (a write_file then reads as written): this measures how often that
        # happens before it is made a failure for every caller.
        Rails.logger.warn("[KubernetesRuntime] Exec stream closed before its exit status: " \
                          "#{handle.namespace}/#{handle.pod_name} (stdin: #{stdin_io ? 'yes' : 'no'})")
        raise ExecConnectionError, "exec connection closed before the exit status" if opts[:require_status]
      end

      [ stdout, stderr, exit_code ]
    rescue StandardError => e
      # Temporal cancels an activity by raising into its thread wherever it stands.
      # Answering that with a failed exec let a timed-out attempt carry on against a
      # container its workflow had already torn down.
      raise if Temporalio::Error.canceled?(e)
      raise if e.is_a?(ExecTimeoutError) || e.is_a?(ExecConnectionError)

      # Tearing the connection down from the reader thread can also break a
      # write still in flight on this one (IOError: stream closed in another
      # thread). The callback already recorded — and logged — the real cause, so
      # report that and stay quiet about the fallout.
      unreachable ||= e if e.is_a?(ContainerUnreachableError)

      if unreachable
        raise unreachable if opts[:raise_on_unreachable]
      else
        Rails.logger.warn("[KubernetesRuntime] Exec failed: #{e.message}")
        raise ExecConnectionError, "exec connection failed: #{e.message}" if opts[:raise_on_connection_error]
      end

      [ "", "", 1 ]
    end

    def handshake_error?(error)
      error.is_a?(::WebSocket::Error::Handshake)
    end

    def build_unreachable_error(handle, ws)
      handshake = ws.respond_to?(:handshake) ? ws.handshake : nil

      ContainerUnreachableError.new(
        status_code: handshake_status_code(handshake),
        container_identifier: "#{handle.namespace}/#{handle.pod_name}"
      )
    end

    # ExecWebsocket hands over the websocket gem's bare
    # WebSocket::Error::Handshake::InvalidStatusCode with no status attached,
    # and WebSocket::Handshake::Client raises out of #<< before it records the
    # response (its #headers still hold *our* request headers). The raw response
    # text it accumulated is the only place the status survives, so read it
    # defensively and fall back to "no status" rather than fighting the gem.
    def handshake_status_code(handshake)
      return nil if handshake.nil?

      raw = handshake.instance_variable_get(:@data).to_s
      raw[HANDSHAKE_STATUS_LINE, 1]&.to_i
    rescue StandardError
      nil
    end

    def build_exec_params(handle, cmd, opts)
      params = {
        stdin: false,
        stdout: true,
        stderr: true,
        tty: false
      }
      params[:stdin] = true if opts[:stdin_io] || opts[:stdin]
      params[:container] = handle.container_name if handle.container_name.present?

      command = build_exec_command(cmd, params[:tty])
      params[:command] = command

      params
    end

    def exit_code_from_status_payload(payload)
      status = JSON.parse(payload)
      return 0 if status.is_a?(Hash) && status["status"] == "Success"

      code = status.is_a?(Hash) ? exit_code_cause(status)&.fetch("message", nil).to_s : ""
      return code.to_i if code.match?(/\A-?\d+\z/)

      1
    rescue JSON::ParserError
      1
    end

    def exit_code_cause(status)
      Array(status.dig("details", "causes")).find { |cause| cause["reason"] == "ExitCode" }
    end

    # What a Status says when it is a failure with no exit code: the command never ran, or
    # the node cannot tell how it ended. nil for any other Status.
    def failure_without_exit_code(payload)
      status = JSON.parse(payload)
      return unless status.is_a?(Hash) && status["status"] == "Failure" && exit_code_cause(status).nil?

      status["message"].presence || "the exec failed without an exit code"
    rescue JSON::ParserError
      nil
    end

    def websocket_closed?(ws, ws_state)
      ws_state[:closed] || ws.nil? || ws.closed?
    end

    def build_exec_command(cmd, _tty)
      if cmd.is_a?(String)
        [ "/bin/sh", "-c", cmd ]
      elsif cmd.is_a?(Array) && cmd.size == 1
        [ "/bin/sh", "-c", cmd.first.to_s ]
      else
        Array(cmd)
      end
    end

    def build_exec_url(handle, params)
      ns = core_client.send(:build_namespace_prefix, handle.namespace)
      url = URI.parse(core_client.send(:rest_client)["#{ns}pods/#{handle.pod_name}/exec"].url)
      commands = params.delete(:command).map { |value| "command=#{URI.encode_www_form_component(value)}" }
      query = params.map { |key, value| "#{key}=#{value}" }
      url.query = (query + commands).join("&")
      url
    end

    def websocket_headers(close_stdin: false)
      headers = core_client.instance_variable_get(:@headers) || {}
      protocol = close_stdin ? "v5.channel.k8s.io" : "v4.channel.k8s.io"
      headers.merge("Sec-WebSocket-Protocol" => protocol)
    end

    def build_env_vars(env_vars)
      (env_vars || []).filter_map do |pair|
        next if pair.blank?

        key, value = pair.split("=", 2)
        next if key.blank?

        { name: key, value: value.to_s }
      end
    end

    def extract_ports(exposed_ports)
      return [] if exposed_ports.blank?

      exposed_ports.keys.map { |key| key.to_s.split("/").first.to_i }.select(&:positive?)
    end

    def extract_route_token(container_name)
      return nil if container_name.blank?
      return nil unless container_name.start_with?("terminal-")

      container_name.delete_prefix("terminal-")
    end

    def sanitize_name(name)
      sanitized = name.to_s.downcase.gsub(/[^a-z0-9-]/, "-")
      sanitized = sanitized.gsub(/-+/, "-").gsub(/\A-|-$\z/, "")
      sanitized = "aixle" if sanitized.empty?
      sanitized[0, 63]
    end

    def build_strip_middleware(handle, suffix, prefix)
      Kubeclient::Resource.new(
        apiVersion: "traefik.io/v1alpha1",
        kind: "Middleware",
        metadata: {
          name: "#{handle.pod_name}-#{suffix}-strip",
          namespace: handle.namespace,
          labels: session_labels(handle)
        },
        spec: {
          stripPrefix: {
            prefixes: [ prefix ]
          }
        }
      )
    end

    # The app's pages call the file server and the upload server from their own
    # origin, with the pass's cookie, which a browser allows only to an origin named
    # exactly. It runs before terminal-auth: a preflight carries no cookie.
    def build_cors_middleware(handle)
      Kubeclient::Resource.new(
        apiVersion: "traefik.io/v1alpha1",
        kind: "Middleware",
        metadata: {
          name: "#{handle.pod_name}-cors",
          namespace: handle.namespace,
          labels: session_labels(handle)
        },
        spec: {
          headers: {
            accessControlAllowOriginList: [ "#{Settings.protocol}://#{Settings.domain}" ],
            accessControlAllowMethods: %w[GET POST OPTIONS],
            accessControlAllowHeaders: [ "Content-Type" ],
            accessControlAllowCredentials: true,
            accessControlMaxAge: 600,
            addVaryHeader: true
          }
        }
      )
    end

    def build_ide_compress_middleware(handle)
      Kubeclient::Resource.new(
        apiVersion: "traefik.io/v1alpha1",
        kind: "Middleware",
        metadata: {
          name: "#{handle.pod_name}-ide-compress",
          namespace: handle.namespace,
          labels: session_labels(handle)
        },
        spec: { compress: { includedContentTypes: IDE_COMPRESSED_TYPES } }
      )
    end

    def build_terminal_auth_middleware(namespace = traefik_namespace)
      Kubeclient::Resource.new(
        apiVersion: "traefik.io/v1alpha1",
        kind: "Middleware",
        metadata: {
          name: traefik_auth_middleware,
          namespace: namespace,
          labels: resource_labels(namespace: namespace)
        },
        spec: {
          forwardAuth: {
            address: "#{internal_service_url('web', 4000)}/api/v1/internal/ws_auth",
            # ws_auth reads the path from X-Forwarded-Uri. Trusted, that header
            # is whatever the browser sent, and the gate would authorize one
            # surface while Traefik routes to another.
            trustForwardHeader: false,
            authResponseHeadersRegex: TERMINAL_AUTH_RESPONSE_HEADERS_REGEX,
            addAuthCookiesToResponse: TERMINAL_AUTH_RESPONSE_COOKIES
          }
        }
      )
    end

    def build_route(handle, suffix, port, middlewares)
      service = {
        name: handle.service_name,
        namespace: handle.namespace,
        port: port
      }

      {
        match: build_route_match(handle, suffix),
        kind: "Rule",
        middlewares: middlewares.map { |name| { name: name } },
        services: [ service ]
      }
    end

    def build_route_match(handle, suffix)
      path_match = "PathPrefix(`/t/#{handle.route_token}/#{suffix}`)"
      host = route_domain_host(handle.route_token)
      return path_match if host.blank?

      "Host(`#{host}`) && #{path_match}"
    end

    def route_domain_host(route_token)
      ContainerAddress.host(route_token).presence || Settings.domain.to_s.strip.presence
    end

    def traefik_entrypoint
      kube_setting(:traefik_entrypoint)
    end

    def traefik_auth_middleware
      kube_setting(:traefik_auth_middleware)
    end

    def runtime_namespace
      kube_setting(:namespace)
    end

    def traefik_namespace
      runtime_namespace
    end

    def resource_labels(namespace:)
      {
        "aixle.com/runtime-origin" => runtime_namespace,
        "aixle.com/runtime-namespace" => namespace
      }
    end

    # The identity every object of one session carries. Applied uniformly to the
    # Pod, the Service, the IngressRoute and both strip Middlewares so the whole
    # set can be found (and reaped) from the pod name alone — before this was
    # uniform, only pods were labelled and a dead node's Service/IngressRoute
    # could not be attributed to anything.
    def session_labels(handle)
      resource_labels(namespace: handle.namespace).merge(pod_selector_labels(handle))
    end

    def pod_selector_labels(handle)
      {
        "app" => RUNTIME_APP_LABEL,
        CONTAINER_LABEL => handle.pod_name
      }
    end

    def namespace_for(context)
      context = (context || {}).with_indifferent_access

      if context[:project_id].present?
        return sanitize_name("#{runtime_namespace}-project-#{context[:project_id]}")
      end

      if context[:user_id].present?
        return sanitize_name("#{runtime_namespace}-user-#{context[:user_id]}")
      end

      runtime_namespace
    end

    def isolated_runtime_namespace?(namespace)
      namespace.present? && namespace != runtime_namespace
    end

    def workspace_dir
      kube_setting(:workspace_dir)
    end

    def image_pull_policy
      kube_setting(:image_pull_policy)
    end

    # A moving tag (none, or `latest`) under IfNotPresent runs whichever copy a
    # node happened to cache — a fleet of mixed CLI versions. Such an image is
    # pulled every time; a pinned tag or a digest keeps the configured policy.
    def image_pull_policy_for(image)
      reference = image.to_s
      return image_pull_policy if reference.include?("@sha256:")

      tag = reference.split("/").last.to_s.split(":", 2)[1]
      tag.blank? || tag == "latest" ? "Always" : image_pull_policy
    end

    # Always: no raw sockets, and no privilege escalation (setuid) unless the spec
    # asks for it — an image whose non-root agent user has sudo. The full
    # restricted profile additionally needs every agent image to run as a non-root
    # user, so it is switched on per deployment once those images are rolled out;
    # a pod that keeps sudo also keeps the capabilities sudo and its root need.
    def agent_security_context(spec = {})
      escalate = spec[:privilege_escalation] == true
      base = { allowPrivilegeEscalation: escalate, capabilities: { drop: [ "NET_RAW" ] } }
      return base unless kube_setting(:restricted_agent_pods).to_s == "true"
      return base.merge(runAsNonRoot: true, seccompProfile: { type: "RuntimeDefault" }) if escalate

      { runAsNonRoot: true, allowPrivilegeEscalation: false,
        capabilities: { drop: [ "ALL" ] }, seccompProfile: { type: "RuntimeDefault" } }
    end

    # A tool run is sized by its host_config limits, as it is on Docker — requests
    # equal to the limits, since a short sandboxed run should get what it asks
    # for and nothing more. Agent pods keep the deployment's runtime sizing.
    # (Docker's PidsLimit has no per-container counterpart in a pod spec.)
    def container_resources(spec)
      host = spec[:host_config] || {}
      return runtime_container_resources unless (spec[:labels] || {})["aixle.type"] == "tool_execution"

      memory = host["Memory"].to_i
      quota = host["CpuQuota"].to_i
      return runtime_container_resources unless memory.positive? && quota.positive?

      millicores = (quota.to_f / (host["CpuPeriod"] || 100_000).to_f * 1000).ceil
      sized = { cpu: "#{millicores}m", memory: memory.to_s }
      { requests: sized, limits: sized }
    end

    def main_container_status(pod, handle)
      statuses = Array(pod&.status&.containerStatuses)
      name = handle.container_name || DEFAULT_CONTAINER_NAME
      statuses.find { |status| status.name == name } || statuses.first
    end

    def main_container_spec(pod, handle)
      containers = Array(pod&.spec&.containers)
      name = handle.container_name || DEFAULT_CONTAINER_NAME
      containers.find { |container| container.name == name } || containers.first
    end

    def terminated_exit_code(pod, handle)
      terminated = main_container_status(pod, handle)&.state&.terminated
      return terminated.exitCode.to_i if terminated

      case pod&.status&.phase.to_s
      when "Succeeded" then 0
      when "Failed" then -1
      end
    end

    def raise_if_image_unpullable(pod, handle)
      waiting = main_container_status(pod, handle)&.state&.waiting
      reason = waiting&.reason.to_s
      return unless IMAGE_PULL_HOPELESS.include?(reason) ||
                    (IMAGE_PULL_RETRYING.include?(reason) && pod_age(pod) > IMAGE_PULL_GRACE)

      raise ImagePullError, [ reason, waiting.message.presence ].compact.join(": ")
    end

    def pod_age(pod)
      started = Time.zone.parse((pod.status&.startTime || pod.metadata&.creationTimestamp).to_s)
      started ? Time.current - started : 0
    end

    def runtime_container_resources
      {
        requests: {
          cpu: kube_setting(:runtime_requests_cpu).to_s,
          memory: kube_setting(:runtime_requests_memory).to_s
        },
        limits: {
          cpu: kube_setting(:runtime_limits_cpu).to_s,
          memory: kube_setting(:runtime_limits_memory).to_s
        }
      }
    end

    def agents_image_pull_secrets
      raw = kube_setting(:agents_image_pull_secrets)

      values = case raw
      when String
        raw.split(",")
      when Array
        raw
      else
        Array(raw)
      end

      values.map(&:to_s).map(&:strip).reject(&:blank?).uniq
    end

    # Pins every pod this runtime builds — agent sessions and tool runs alike —
    # to the dedicated agent node group, when one is configured
    # (`kubernetes.agents_node_pool`, see config/settings.yml for the value
    # format). A tool run executes a user-supplied image, the same trust level as
    # a session; on the platform pool tool pods competed with web for CPU and on
    # prod (2026-12-03) drove the platform group to its maximum size.
    #
    # Nothing configured => neither key is written, and the pod spec stays byte
    # for byte what it was before this existed. That default is load-bearing: an
    # empty `nodeSelector`/`tolerations` pair, or one naming a node group that
    # does not exist yet, leaves every runtime pod Pending.
    def apply_agents_node_pool(pod_spec)
      entries = agents_node_pool_entries
      return if entries.empty?

      pod_spec[:nodeSelector] = entries.to_h { |entry| [ entry[:key], entry[:value] ] }
      pod_spec[:tolerations] = entries.map do |entry|
        {
          key: entry[:key],
          operator: "Equal",
          value: entry[:value],
          effect: entry[:effect]
        }
      end
    end

    # Parses `key=value[:Effect]` entries into the node label / taint toleration
    # pairs above. One entry drives both sides, so the selector and the
    # toleration can never drift apart. Unparseable entries are dropped rather
    # than raised on: a typo in a ConfigMap must not take agent scheduling down.
    def agents_node_pool_entries
      raw = kube_setting(:agents_node_pool)
      values = raw.is_a?(Array) ? raw : raw.to_s.split(",")

      values.filter_map do |value|
        entry = value.to_s.strip
        next if entry.blank?

        selector, effect = entry.split(":", 2)
        label_key, label_value = selector.to_s.split("=", 2)
        next if label_key.blank? || label_value.blank?

        {
          key: label_key.strip,
          value: label_value.strip,
          effect: effect.to_s.strip.presence || "NoSchedule"
        }
      end
    end

    def service_account_token_path
      kube_setting(:service_account_token_path)
    end

    def service_account_ca_path
      kube_setting(:service_account_ca_path)
    end

    def kubeconfig_path
      kube_setting(:kubeconfig_path)
    end

    def core_client
      @core_client ||= Kubeclient::Client.new(
        kube_endpoint,
        "v1",
        ssl_options: kube_ssl_options,
        auth_options: kube_auth_options,
        timeouts: API_TIMEOUTS
      )
    end

    def traefik_client
      return @traefik_client if defined?(@traefik_client)

      client = Kubeclient::Client.new(
        traefik_api_endpoint,
        "v1alpha1",
        ssl_options: kube_ssl_options,
        auth_options: kube_auth_options,
        timeouts: API_TIMEOUTS
      )

      read_with_retry { client.discover } unless client.discovered

      @traefik_client = client
    end

    def networking_client
      return @networking_client if defined?(@networking_client)

      client = Kubeclient::Client.new(
        "#{kube_endpoint}/apis/networking.k8s.io",
        "v1",
        ssl_options: kube_ssl_options,
        auth_options: kube_auth_options,
        timeouts: API_TIMEOUTS
      )

      read_with_retry { client.discover } unless client.discovered

      @networking_client = client
    end

    def traefik_api_endpoint
      "#{kube_endpoint}/apis/traefik.io"
    end

    def kube_endpoint
      return @kube_endpoint if defined?(@kube_endpoint)

      if in_cluster?
        host = kube_setting(:service_host)
        port = kube_setting(:service_port)
        @kube_endpoint = "https://#{host}:#{port}"
      else
        config = kube_config
        @kube_endpoint = config.context.api_endpoint
      end
    end

    def kube_ssl_options
      return @kube_ssl_options if defined?(@kube_ssl_options)

      if in_cluster?
        @kube_ssl_options = { ca_file: service_account_ca_path }
      else
        config = kube_config
        @kube_ssl_options = config.context.ssl_options
      end
    end

    def kube_auth_options
      return @kube_auth_options if defined?(@kube_auth_options)

      if in_cluster?
        @kube_auth_options = { bearer_token_file: service_account_token_path }
      else
        config = kube_config
        @kube_auth_options = config.context.auth_options
      end
    end

    def kube_config
      @kube_config ||= Kubeclient::Config.read(kubeconfig_path)
    end

    def in_cluster?
      File.exist?(service_account_token_path)
    end

    def ready_timeout
      kube_setting(:ready_timeout).to_i
    end

    def image_pull_timeout
      kube_setting(:image_pull_timeout).to_i
    end

    def ready_interval
      kube_setting(:ready_interval).to_f
    end

    def api_retry_interval
      kube_setting(:api_retry_interval).to_f
    end

    def ensure_runtime_namespace_resources(handle, namespace_context)
      return unless isolated_runtime_namespace?(handle.namespace)

      ensure_namespace(handle.namespace, namespace_context)
      ensure_runtime_image_pull_secrets(handle.namespace)
      ensure_terminal_auth_middleware(handle.namespace)
      ensure_runtime_network_policies(handle.namespace)
    end

    def ensure_runtime_image_pull_secrets(namespace)
      agents_image_pull_secrets.each do |secret_name|
        ensure_image_pull_secret(namespace, secret_name)
      end
    end

    def ensure_image_pull_secret(namespace, secret_name)
      ensure_present(
        "secret #{secret_name}", namespace,
        get: -> { core_client.get_secret(secret_name, namespace) },
        create: lambda {
          # No retry of its own: #ensure_present repeats the whole create.
          source_secret = core_client.get_secret(secret_name, runtime_namespace)
          payload = {
            apiVersion: "v1",
            kind: "Secret",
            metadata: {
              name: secret_name,
              namespace: namespace
            },
            type: source_secret.type,
            data: source_secret.data
          }

          core_client.create_secret(Kubeclient::Resource.new(payload))
        }
      )
      nil
    end

    def ensure_namespace(namespace, context)
      ensure_present(
        "namespace", namespace,
        get: -> { core_client.get_namespace(namespace) },
        create: -> { core_client.create_namespace(build_namespace_resource(namespace, context)) }
      )
    end

    # Every session of a project or user shares one runtime namespace, so two
    # sessions starting together both find a bootstrap object missing and both
    # create it. The one that gets 409 has what it wanted: the object exists.
    # Only a 404 counts as missing; any other read error is raised, a transient
    # one once its retries are used. The create is repeated like the read: one
    # that was applied but whose answer was lost gets that same 409.
    def ensure_present(description, namespace, get:, create:)
      read_with_retry(&get)
    rescue Kubeclient::ResourceNotFoundError
      begin
        retry_transient(CREATE_ATTEMPTS, &create)
      rescue Kubeclient::HttpError => e
        raise unless e.error_code.to_i == 409

        Rails.logger.info("[KubernetesRuntime] #{description} already exists in #{namespace}: created concurrently")
        read_with_retry(&get)
      end
    end

    def build_namespace_resource(namespace, context)
      Kubeclient::Resource.new(
        apiVersion: "v1",
        kind: "Namespace",
        metadata: {
          name: namespace,
          labels: namespace_labels(namespace, context)
        }
      )
    end

    def namespace_labels(namespace, context)
      context = (context || {}).with_indifferent_access

      labels = resource_labels(namespace: namespace)

      if context[:project_id].present?
        labels["aixle.com/scope"] = "project"
        labels["aixle.com/project-id"] = context[:project_id].to_s
      elsif context[:user_id].present?
        labels["aixle.com/scope"] = "user"
        labels["aixle.com/user-id"] = context[:user_id].to_s
      else
        labels["aixle.com/scope"] = "shared"
      end

      labels
    end

    # Creates the namespace's terminal-auth middleware, and repairs one created
    # by an older build: those forwarded the browser's Cookie header to the pod,
    # or trusted the X-Forwarded-* headers the browser sent.
    def ensure_terminal_auth_middleware(namespace = traefik_namespace)
      existing = begin
        read_with_retry { traefik_client.get_entity("middlewares", traefik_auth_middleware, namespace) }
      rescue Kubeclient::ResourceNotFoundError
        nil
      end
      if existing.nil?
        begin
          return retry_transient(CREATE_ATTEMPTS) do
            traefik_client.create_entity("Middleware", "middlewares", build_terminal_auth_middleware(namespace))
          end
        rescue Kubeclient::HttpError => e
          raise unless e.error_code.to_i == 409

          # A concurrent session created it first: check theirs like any other.
          Rails.logger.info("[KubernetesRuntime] middleware #{traefik_auth_middleware} already exists in #{namespace}: created concurrently")
          existing = read_with_retry { traefik_client.get_entity("middlewares", traefik_auth_middleware, namespace) }
        end
      end

      return existing if current_terminal_auth_middleware?(existing)

      repair_terminal_auth_middleware(namespace)
    end

    def current_terminal_auth_middleware?(middleware)
      forward_auth = middleware.spec&.forwardAuth
      forward_auth&.authResponseHeadersRegex == TERMINAL_AUTH_RESPONSE_HEADERS_REGEX &&
        Array(forward_auth&.addAuthCookiesToResponse) == TERMINAL_AUTH_RESPONSE_COOKIES &&
        forward_auth&.trustForwardHeader != true
    end

    # The deployed runtime role may create and delete middlewares but not patch
    # them (aixle-infra kube/helmfile/values/aixle-app/common.yaml), so a refused
    # patch falls back to replacing the object. Routes that name it recover as
    # soon as the new one exists.
    def repair_terminal_auth_middleware(namespace)
      traefik_client.patch_entity(
        "middlewares", traefik_auth_middleware,
        { spec: { forwardAuth: { trustForwardHeader: false,
                                  authResponseHeadersRegex: TERMINAL_AUTH_RESPONSE_HEADERS_REGEX,
                                  addAuthCookiesToResponse: TERMINAL_AUTH_RESPONSE_COOKIES } } },
        "merge-patch", namespace
      )
    rescue Kubeclient::HttpError => e
      raise unless [ 403, 405 ].include?(e.error_code.to_i)

      Rails.logger.warn("[KubernetesRuntime] Replacing #{traefik_auth_middleware} in #{namespace}: patch refused (#{e.error_code})")
      traefik_client.delete_entity("middlewares", traefik_auth_middleware, namespace)
      retry_transient(CREATE_ATTEMPTS) do
        traefik_client.create_entity("Middleware", "middlewares", build_terminal_auth_middleware(namespace))
      end
    end

    def ensure_runtime_network_policies(namespace)
      runtime_network_policies(namespace).each do |policy|
        ensure_network_policy(namespace, policy)
      end
    end

    def ensure_network_policy(namespace, policy)
      ensure_present(
        "network policy #{policy.metadata[:name]}", namespace,
        get: -> { networking_client.get_entity("networkpolicies", policy.metadata[:name], namespace) },
        create: -> { networking_client.create_entity("NetworkPolicy", "networkpolicies", policy) }
      )
    end

    def runtime_network_policies(namespace)
      [
        build_default_deny_network_policy(namespace),
        build_traefik_ingress_network_policy(namespace),
        build_traefik_ingress_network_policy(namespace, name: "runtime-allow-traefik-view-ingress", ports: [ VIEW_PORT ]),
        build_traefik_ingress_network_policy(namespace, name: "runtime-allow-traefik-upload-ingress", ports: [ UPLOAD_PORT ]),
        build_pages_app_ingress_network_policy(namespace),
        build_dns_egress_network_policy(namespace),
        build_aixle_service_egress_network_policy(namespace),
        build_mcp_proxy_egress_network_policy(namespace),
        build_public_internet_egress_network_policy(namespace)
      ]
    end

    def build_default_deny_network_policy(namespace)
      Kubeclient::Resource.new(
        apiVersion: "networking.k8s.io/v1",
        kind: "NetworkPolicy",
        metadata: {
          name: "runtime-default-deny",
          namespace: namespace
        },
        spec: {
          podSelector: {},
          policyTypes: [ "Ingress", "Egress" ]
        }
      )
    end

    # The read-only terminal's port gets a policy of its own rather than an entry
    # in the first: policies only ever add up, and the runtime may create them but
    # not update one that already exists in a project's namespace.
    def build_traefik_ingress_network_policy(namespace, name: "runtime-allow-traefik-ingress", ports: DEFAULT_TRAEFIK_PORTS)
      Kubeclient::Resource.new(
        apiVersion: "networking.k8s.io/v1",
        kind: "NetworkPolicy",
        metadata: {
          name: name,
          namespace: namespace
        },
        spec: {
          podSelector: {},
          policyTypes: [ "Ingress" ],
          ingress: [
            {
              from: [
                {
                  namespaceSelector: {
                    matchLabels: {
                      "kubernetes.io/metadata.name" => runtime_namespace
                    }
                  },
                  podSelector: {
                    matchLabels: {
                      "app" => "traefik"
                    }
                  }
                },
                {
                  namespaceSelector: {
                    matchLabels: {
                      "kubernetes.io/metadata.name" => runtime_namespace
                    }
                  },
                  podSelector: {
                    matchLabels: {
                      "app.kubernetes.io/name" => "traefik"
                    }
                  }
                }
              ],
              ports: ports.map do |port|
                { protocol: "TCP", port: port }
              end
            }
          ]
        }
      )
    end

    def build_dns_egress_network_policy(namespace)
      Kubeclient::Resource.new(
        apiVersion: "networking.k8s.io/v1",
        kind: "NetworkPolicy",
        metadata: {
          name: "runtime-allow-dns-egress",
          namespace: namespace
        },
        spec: {
          podSelector: {},
          policyTypes: [ "Egress" ],
          egress: [
            {
              to: [
                {
                  namespaceSelector: {
                    matchLabels: {
                      "kubernetes.io/metadata.name" => "kube-system"
                    }
                  }
                }
              ],
              ports: [
                { protocol: "UDP", port: 53 },
                { protocol: "TCP", port: 53 }
              ]
            }
          ]
        }
      )
    end

    # `pages` proxies a page's App tab straight to its page agent's pod, on the one live
    # app port (docs/design/interactive-pages.md §15).
    def build_pages_app_ingress_network_policy(namespace)
      Kubeclient::Resource.new(
        apiVersion: "networking.k8s.io/v1",
        kind: "NetworkPolicy",
        metadata: {
          name: "runtime-allow-pages-app-ingress",
          namespace: namespace
        },
        spec: {
          podSelector: {},
          policyTypes: [ "Ingress" ],
          ingress: [
            {
              from: [
                {
                  namespaceSelector: { matchLabels: { "kubernetes.io/metadata.name" => runtime_namespace } },
                  podSelector: { matchLabels: { "app" => "pages" } }
                }
              ],
              ports: [ { protocol: "TCP", port: Pages::AppTarget::PORT } ]
            }
          ]
        }
      )
    end

    def build_aixle_service_egress_network_policy(namespace)
      services = [
        [ "web", 4000 ],
        [ "mcp", 4002 ],
        [ "otlp-ingest", 4318 ]
      ]

      Kubeclient::Resource.new(
        apiVersion: "networking.k8s.io/v1",
        kind: "NetworkPolicy",
        metadata: {
          name: "runtime-allow-aixle-service-egress",
          namespace: namespace
        },
        spec: {
          podSelector: {},
          policyTypes: [ "Egress" ],
          egress: services.map do |app, port|
            {
              to: [
                {
                  namespaceSelector: {
                    matchLabels: {
                      "kubernetes.io/metadata.name" => runtime_namespace
                    }
                  },
                  podSelector: {
                    matchLabels: {
                      "app" => app
                    }
                  }
                }
              ],
              ports: [
                { protocol: "TCP", port: port }
              ]
            }
          end
        }
      )
    end

    # Its own policy, not a fourth service in runtime-allow-aixle-service-egress:
    # ensure_present only creates, so a namespace made before the proxy existed
    # would keep that policy's old version and never reach the proxy.
    def build_mcp_proxy_egress_network_policy(namespace)
      Kubeclient::Resource.new(
        apiVersion: "networking.k8s.io/v1",
        kind: "NetworkPolicy",
        metadata: {
          name: "runtime-allow-mcp-proxy-egress",
          namespace: namespace
        },
        spec: {
          podSelector: {},
          policyTypes: [ "Egress" ],
          egress: [
            {
              to: [
                {
                  namespaceSelector: {
                    matchLabels: {
                      "kubernetes.io/metadata.name" => runtime_namespace
                    }
                  },
                  podSelector: {
                    matchLabels: {
                      "app" => "mcp-proxy"
                    }
                  }
                }
              ],
              ports: [ { protocol: "TCP", port: MCP_PROXY_PORT } ]
            }
          ]
        }
      )
    end

    def build_public_internet_egress_network_policy(namespace)
      egress = [
        {
          to: [
            {
              ipBlock: build_ip_block("0.0.0.0/0", runtime_blocked_ipv4_cidrs)
            }
          ]
        }
      ]

      blocked_ipv6 = runtime_blocked_ipv6_cidrs
      if blocked_ipv6.any?
        egress << {
          to: [
            {
              ipBlock: build_ip_block("::/0", blocked_ipv6)
            }
          ]
        }
      end

      Kubeclient::Resource.new(
        apiVersion: "networking.k8s.io/v1",
        kind: "NetworkPolicy",
        metadata: {
          name: "runtime-allow-public-internet-egress",
          namespace: namespace
        },
        spec: {
          podSelector: {},
          policyTypes: [ "Egress" ],
          egress: egress
        }
      )
    end

    def build_ip_block(cidr, except_cidrs)
      block = { cidr: cidr }
      except_values = Array(except_cidrs).map(&:to_s).map(&:strip).reject(&:blank?).uniq
      block[:except] = except_values if except_values.any?
      block
    end

    def runtime_blocked_ipv4_cidrs
      blocked = kube_cidr_list_setting(:runtime_blocked_ipv4_cidrs)
      vpc_cidr = kube_setting(:eks_vpc_cidr).to_s.strip

      (blocked + [ vpc_cidr ]).map(&:to_s).map(&:strip).reject(&:blank?).uniq
    end

    def runtime_blocked_ipv6_cidrs
      kube_cidr_list_setting(:runtime_blocked_ipv6_cidrs)
    end

    def verify_resources(handle, ports)
      ensure_service(handle, ports)
      ensure_middlewares(handle)
      ensure_ingressroute(handle)
    end

    def ensure_service(handle, ports)
      return if ports.blank? && handle.service_ports.blank?

      # The Service is created asynchronously; on the container-startup path the
      # lookup can hit a transient 404 before it becomes visible. Retry within the ready window instead of
      # failing the activity on the first miss.
      deadline = Time.current + ready_timeout
      begin
        read_with_retry { core_client.get_service(handle.service_name, handle.namespace) }
      rescue Kubeclient::ResourceNotFoundError
        if Time.current < deadline
          sleep ready_interval
          retry
        end
        raise
      end
    rescue StandardError => e
      raise "Service not ready: #{handle.service_name} (#{e.message})"
    end

    def ensure_middlewares(handle)
      return if handle.route_token.blank?

      (handle.middleware_names + [ traefik_auth_middleware ]).uniq.each do |name|
        read_with_retry { traefik_client.get_entity("middlewares", name, handle.namespace) }
      end
    rescue StandardError => e
      raise "Middleware not ready: #{e.message}"
    end

    def ensure_ingressroute(handle)
      return if handle.route_token.blank?

      read_with_retry { traefik_client.get_entity("ingressroutes", handle.ingress_name, handle.namespace) }
    rescue StandardError => e
      raise "IngressRoute not ready: #{handle.ingress_name} (#{e.message})"
    end

    def wait_for_ports(handle, ports)
      start_time = Time.current
      timeout = ready_timeout

      loop do
        return true if ports.all? { |port| port_open?(handle, port) }

        elapsed = Time.current - start_time
        if elapsed > timeout
          Rails.logger.warn("[KubernetesRuntime] Ports #{ports.inspect} not open after #{elapsed.round(1)}s, proceeding")
          return true
        end

        sleep ready_interval
      end
    end

    def wait_for_traefik_route(handle)
      traefik_url = "#{traefik_probe_base_url(handle.route_token)}/t/#{handle.route_token}/tty/"
      uri = URI(traefik_url)
      expected_host = route_domain_host(handle.route_token)
      start_time = Time.current
      timeout = ready_timeout

      loop do
        return true if traefik_route_ready?(uri, expected_host, handle)

        elapsed = Time.current - start_time
        if elapsed > timeout
          Rails.logger.warn("[KubernetesRuntime] Traefik route timeout after #{elapsed.round(1)}s for #{handle.route_token}")
          return true
        end
        sleep ready_interval
      end
    end

    def traefik_route_ready?(uri, expected_host, handle)
      request = Net::HTTP::Head.new(uri.request_uri)
      request["Host"] = expected_host if expected_host.present?

      verify_mode = kube_setting(:traefik_verify_tls) ? OpenSSL::SSL::VERIFY_PEER : OpenSSL::SSL::VERIFY_NONE
      response = Net::HTTP.start(
        uri.host, uri.port,
        use_ssl: uri.scheme == "https",
        verify_mode: verify_mode,
        open_timeout: 2, read_timeout: 2
      ) { |http| http.request(request) }

      code = response.code.to_i
      # 200/401/403 = route exists and backend is up (auth middleware responded)
      # 404 = route not registered yet; 502/503 = backend not ready yet
      if [ 200, 401, 403 ].include?(code)
        Rails.logger.info("[KubernetesRuntime] Traefik route ready for #{handle.route_token} (#{code})")
        return true
      end

      Rails.logger.debug("[KubernetesRuntime] Traefik route not ready for #{handle.route_token}: #{code}")
      false
    rescue StandardError => e
      Rails.logger.debug("[KubernetesRuntime] Traefik route not ready: #{e.class} #{e.message}")
      false
    end

    def traefik_probe_base_url(route_token)
      ContainerAddress.http_base(route_token).to_s.strip.presence || "https://#{traefik_service_host}"
    end

    def traefik_service_host
      "traefik.#{runtime_namespace}.svc.cluster.local"
    end

    def internal_service_url(service_name, port)
      "http://#{service_name}.#{runtime_namespace}.svc.cluster.local:#{port}"
    end

    def kube_cidr_list_setting(key)
      value = kube_setting(key)
      values = case value
      when String
        value.split(",")
      when Array
        value
      else
        Array(value)
      end

      values.map(&:to_s).map(&:strip).reject(&:blank?).uniq
    end

    def kube_setting(key)
      Settings.kubernetes.public_send(key)
    end
  end
end
