# frozen_string_literal: true

require "open3"
require "tmpdir"

module ContainerRuntime
  # Canonical in-memory fake for the container runtime boundary (docs/testing.md §4,
  # R3). It is a real ContainerRuntime::BaseRuntime implementing the documented
  # interface against an in-memory virtual filesystem + command router — replacing
  # the old StubSupport machinery (Docker::Container/Kubeclient vendor stubs +
  # any_instance/define_method monkeypatching + manual teardown).
  #
  # Callers obtain it through the existing `ContainerRuntime.build` seam; tests
  # inject it via `stub_container_runtime` (StubSupport), which stubs
  # `ContainerRuntime.build` to return an instance — no per-test vendor stubbing.
  #
  # `exec` returns the documented contract [stdout_lines, stderr_lines, exit_code]
  # (arrays), which callers consume as `result[0].join` / `result[2].zero?`.
  class FakeRuntime < BaseRuntime
    FULL_ID = "abcdef1234567890abcdef"
    # One word as Shellwords.escape writes it: a space in a file name stays inside it.
    SHELL_WORD = /(?:\\.|[^\s\\])+/

    # Mirrors ContainerRuntime::KubernetesRuntime::SESSION_RESOURCE_KINDS — the
    # object kinds one session owns, in the deletion order the BaseRuntime
    # garbage-collection contract promises.
    SESSION_RESOURCE_KINDS = %w[IngressRoute Middleware Service Pod].freeze

    # Lightweight container handle: create_container returns this; the runtime's
    # own methods key off the in-memory FS, not the handle, so it only carries id.
    Handle = Struct.new(:id) do
      def is_a?(klass)
        klass == FakeRuntime::Handle || super
      end
    end

    attr_reader :fs, :execs, :exec_options, :agent_type, :deleted_session_resources, :uploads, :cleaned_sessions, :created_specs

    def initialize(agent_type: "claude_code", filesystem: nil)
      super()
      @agent_type = agent_type
      @fs = filesystem || build_filesystem(agent_type)
      @execs = []
      @exec_options = []
      @written_files = {}
      @exec_failures = []
      @unreachable_execs = []
      @raising_execs = []
      @unreadable_paths = []
      @unwritable_paths = {}
      @uploads = []
      @upload_handler = nil
      @terminal_pane = ""
      @terminal_log_mtime = nil
      @default_container_status = :running
      @container_statuses = {}
      @container_terminations = {}
      @container_stdout = ""
      @session_resources = []
      @deleted_session_resources = []
      @undeletable_resource_names = []
      @cleaned_sessions = []
      @created_specs = []
    end

    # Liveness injection: answer #container_status with `status` for one container
    # id, or for every container when `container_id:` is omitted. Mirrors the
    # vocabulary documented on BaseRuntime#container_status. Passing an exception
    # instance makes the lookup raise instead (both real runtimes swallow control
    # plane errors into :unknown, so this models a caller-visible failure).
    def set_container_status(status, container_id: nil)
      if container_id.nil?
        @default_container_status = status
      else
        @container_statuses[container_id.to_s] = status
      end
      self
    end

    # What #container_termination answers for one container id, or for every
    # container when `container_id:` is omitted. Defaults to nil — no record.
    def set_container_termination(details, container_id: nil)
      @container_terminations[container_id&.to_s] = details
      self
    end

    # What the container wrote to its own stdout, which #container_logs hands back.
    def set_container_stdout(text)
      @container_stdout = text
      self
    end

    # What the container's direct upload does with the bytes. The default records the
    # transfer and nothing else; a test that needs the object to exist afterwards supplies
    # a block that puts it wherever it is going to be read from.
    def on_upload(&block)
      @upload_handler = block
      self
    end

    # Command failure injection: register a substring of the command line and
    # the failure to answer it with. Everything else keeps succeeding, so the
    # default behavior is unchanged for callers that never call this. `times:`
    # limits it to the first N matching commands, for a failure that clears.
    def fail_exec(substring, stderr: "", exit_code: 1, times: nil)
      @exec_failures << { substring: substring, stderr: stderr, exit_code: exit_code, remaining: times }
    end

    # Make #exec! answer as a vanished container for commands matching
    # `substring` — the case real runtimes signal with ContainerUnreachableError
    # rather than an exit code (see BaseRuntime#exec!). #exec is unaffected,
    # mirroring the two methods' documented difference.
    def unreachable_on_exec(substring)
      @unreachable_execs << substring
      self
    end

    # Read failure injection: both real runtimes answer nil for a file they could
    # not pull (tar/archive error, exec hiccup) — the same nil a missing file
    # produces. Callers that must tell those two apart (SessionContextService's TOML
    # append refuses to overwrite a file it failed to read) need the second case to
    # be reachable, so the path stays in #fs and only the read fails.
    def fail_read(path)
      @unreadable_paths << path.to_s
      self
    end

    # Write failure injection: both real runtimes answer false for a file they could
    # not place (tar stream or exec error, tar exiting non-zero) rather than raising.
    # `path` is a String or, for names with a random part, a Regexp. `exit_code: nil`
    # stands for a write whose answer was lost.
    def fail_write(path, reason: nil, exit_code: 2)
      @unwritable_paths[path] = { reason: reason, exit_code: exit_code }
      self
    end

    # Exec failure injection for the case an exit code cannot express: the call
    # itself blows up (websocket upgrade error, connection reset), which both real
    # runtimes let propagate out of #exec. Callers whose behaviour depends on
    # telling "the command answered no" apart from "the command could not answer"
    # need this second case to be reachable.
    def raise_on_exec(substring, error: nil)
      @raising_execs << { substring: substring, error: error || StandardError.new("exec failed") }
      self
    end

    # The pane `tmux capture-pane` is asked for, and the mtime `stat` reports for
    # the captured log. Both back Sessions::LiveLogReader's single exec and
    # Sessions::Snapshot's.
    def set_terminal_pane(text, last_output_at: nil)
      @terminal_pane = text
      @terminal_log_mtime = last_output_at
      self
    end

    # The agent pane's process as tmux reports it once it has exited: its status and what
    # the kept pane shows (Sessions::Snapshot::Parts `agent_exit`). A process killed by a
    # signal has no status, only the signal. Neither is a live pane.
    def set_agent_exit(status, pane: "", signal: nil)
      @agent_exit = (status || signal) && { status: status, signal: signal, pane: pane }
      self
    end

    # A chat session's bridge state file (Sessions::Snapshot::Parts `bridge`); nil: no bridge.
    def set_bridge_status(state, error: nil)
      @bridge_status = state && { state: state, error: error, bridge: "1" }
      self
    end

    # The clients `tmux list-clients` reports on the agent pane, as [read_only, last_input_at]
    # pairs, and the container clock that comes with them.
    def set_terminal_clients(clients, now: Time.current)
      @terminal_clients = clients
      @terminal_clock = now
      self
    end

    # -- Lifecycle ------------------------------------------------------------

    def pull_image(image)
      { status: :cached, image: image, duration_seconds: 0 }
    end

    def create_container(spec)
      @created_specs << spec
      Handle.new(FULL_ID)
    end

    def start_container(id)
      resolve_container(id)
    end

    def wait_for_ready(_id, _ports = [])
      true
    end

    def stop_container(_id, _timeout = nil, _options = {})
      nil
    end

    def remove_container(_id, _options = {})
      nil
    end

    def remove_image(_image)
      nil
    end

    def image_digest(image)
      "#{image}@sha256:#{'a' * 64}"
    end

    # -- Execution ------------------------------------------------------------

    # Runs once, the next time a command matching `substring` is executed, before it is
    # answered: what else happens while an exec is in flight (another path finishing the
    # session while a check reads its terminal).
    def on_next_exec(substring, &block)
      (@exec_hooks ||= []) << [ substring, block ]
      self
    end

    # Answers the next exec whose command contains `substring`, ahead of every other
    # route: for a whole shell program whose effects the fake cannot model
    # (Sessions::Checkpoint and Sessions::Restore run one script each). The test states
    # what the script printed and how it exited.
    def answer_exec(substring, stdout: "", stderr: "", exit_code: 0)
      (@exec_answers ||= []) << { substring: substring, stdout: stdout, stderr: stderr, exit_code: exit_code }
      self
    end

    # Runs every exec whose command contains `substring` in a real `sh`, against the
    # virtual FS laid out under a scratch directory: for a shell program whose behaviour
    # is what the test is about (Sessions::Chat::Reader cuts at line ends and filters in
    # the container). Absolute paths under `/home/` in the command and its output are
    # mapped to and from that directory.
    def run_exec_in_shell(substring)
      (@shell_routes ||= []) << substring
      self
    end

    def exec(_id, cmd, opts = {})
      @execs << cmd
      @exec_options << opts
      if (hook = @exec_hooks&.find { |substring, _| command_string(cmd).include?(substring) })
        @exec_hooks.delete(hook)
        hook.last.call
      end
      if (answer = @exec_answers&.find { |a| command_string(cmd).include?(a[:substring]) })
        @exec_answers.delete(answer)
        return [ [ answer[:stdout] ], [ answer[:stderr] ], answer[:exit_code] ]
      end
      return run_shell(cmd) if @shell_routes&.any? { |substring| command_string(cmd).include?(substring) }
      raising = @raising_execs.find { |r| command_string(cmd).include?(r[:substring]) }
      raise raising[:error] if raising

      # Sessions::Snapshot reads every part in one exec. Each part is answered on its own,
      # and a fail_exec on a part's command fails only that part, as the shell would.
      return snapshot_read(command_string(cmd)) if command_string(cmd).include?(::Sessions::Snapshot::Command::MARKER_PREFIX)

      failure = @exec_failures.find do |f|
        command_string(cmd).include?(f[:substring]) && (f[:remaining].nil? || f[:remaining].positive?)
      end
      if failure
        failure[:remaining] -= 1 if failure[:remaining]
        return [ [ "" ], [ failure[:stderr] ], failure[:exit_code] ]
      end

      # Sessions::LogCollector asks for its declared logs and their sizes in one exec,
      # letting the container's shell expand the globs. Answer from the virtual FS in the
      # `path|size` shape it parses, and route it before the `stat` probe below — the
      # listing loop contains a `stat -c %s "$f"` that probe would otherwise claim.
      if command_string(cmd).include?("for f in") && command_string(cmd).include?("stat -c %s")
        return [ [ log_listing(command_string(cmd)) ], [ "" ], 0 ]
      end

      # Sessions::LogCollector has the container mask a log into a copy, PUT the copy and
      # remove it. The masker is the container's own script, run for real against the
      # virtual FS with the redaction list Sessions::SecretRegistry published into it.
      if (m = command_string(cmd).match(%r{python3 /opt/mitm/aixle_redact\.py file (\S+) (\S+) (\S+) && curl .*-T \S+ (\S+);}))
        copy = m[3]
        written = run_masker(m[1], Shellwords.split(m[2]).first.to_s, copy)
        return [ [ "" ], [ "masker failed" ], 1 ] if written.nil?

        target = Shellwords.split(m[4]).first.to_s
        @uploads << { path: copy, url: target }
        @upload_handler&.call(copy, target, @fs[copy].to_s)
        @fs.delete(copy)
        return [ [ "#{written}\n" ], [ "" ], 0 ]
      end

      # Sessions::LogCollector has the container PUT a log straight to storage. Record the
      # transfer and let the test say what "arrived at the other end" means — the fake
      # models the container, not the object store.
      if (m = command_string(cmd).match(/curl .*-T (#{SHELL_WORD}) (\S+)/o))
        source = Shellwords.split(m[1]).first.to_s
        target = Shellwords.split(m[2]).first.to_s
        return [ [ "" ], [ "curl: (22) no such file" ], 22 ] unless @fs.key?(source)

        @uploads << { path: source, url: target }
        @upload_handler&.call(source, target, @fs[source].to_s)
        return [ [ "" ], [ "" ], 0 ]
      end

      # Sessions::LogCollector reads a bounded tail rather than copying the whole file.
      # An unreadable path fails the way the real `tail` does — non-zero exit, no stdout —
      # because "the read failed" and "the file was empty" are what the collector reports
      # differently.
      if (m = command_string(cmd).match(/\btail -c (\d+) (\S+)/))
        path = Shellwords.split(m[2]).first.to_s
        return [ [ "" ], [ "tail: cannot open '#{path}'" ], 1 ] if @unreadable_paths.include?(path) || !@fs.key?(path)

        content = @fs[path].to_s
        limit = m[1].to_i
        kept = content.bytesize > limit ? content.byteslice(-limit, limit) : content
        return [ [ kept ], [ "" ], 0 ]
      end

      # `test -f <path>` answers through the exit code, not stdout, and it has to
      # reflect the virtual FS: callers use it to tell "the file is not there" apart
      # from "the read failed", which is the whole point of asking.
      if (probe = command_string(cmd).match(/\btest -f (\S+)/))
        return [ [ "" ], [ "" ], @fs.key?(probe[1]) ? 0 : 1 ]
      end

      # Agents::CodexAdapter#credential_preflight stats the auth file directly —
      # answer from the virtual FS: exit 0 + size in bytes when present, non-zero
      # exit (empty stdout) when absent, mirroring what `stat -c%s` reports.
      if (probe = command_string(cmd).match(/\bstat -c\s*(?:%s|'%s\|%a\|%U\|%G')\s+(#{SHELL_WORD})/o))
        path = Shellwords.split(probe[1]).first.to_s
        content = @unreadable_paths.include?(path) ? nil : @fs[path]
        return [ [ "" ], [ "stat: cannot stat #{path}" ], 1 ] if content.nil?

        output = command_string(cmd).include?("%a") ? "#{content.bytesize}|644|root|root" : content.bytesize.to_s
        return [ [ output ], [ "" ], 0 ]
      end

      # Python an adapter runs in the container (every agent image ships python3) is run
      # for real against the virtual FS, so what it does to a file is the outcome a test
      # sees rather than a canned answer.
      return run_python(cmd[2], cmd.drop(3)) if cmd.is_a?(Array) && cmd[0] == "python3" && cmd[1] == "-c"

      [ [ resolve_command(cmd) ], [ "" ], 0 ]
    end

    def exec!(id, cmd, opts = {})
      if @unreachable_execs.any? { |substring| command_string(cmd).include?(substring) }
        @execs << cmd
        @exec_options << opts
        raise ContainerRuntime::ContainerUnreachableError.new(container_identifier: container_identifier(id))
      end

      exec(id, cmd, opts)
    end

    # -- File I/O -------------------------------------------------------------

    # Ownership is recorded, not just the bytes: a file written as root is one
    # the container's own user can neither read nor delete, and `exec` here does
    # not run as root.
    # Runs once, the next time `path` is written, before the bytes land: what else
    # happens while a write is still in flight.
    def on_next_write(path, &block)
      (@write_hooks ||= {})[path.to_s] = block
      self
    end

    def write_file(_id, path, content, mode: 0o644, uid: 0, gid: 0)
      return false if @unwritable_paths.any? { |unwritable, _failure| unwritable === path.to_s }

      @write_hooks&.delete(path.to_s)&.call

      @fs[path] = content
      @written_files[path] = { mode: mode, uid: uid, gid: gid }
      true
    end

    def write_file!(id, path, content, mode: 0o644, uid: 0, gid: 0)
      refused = @unwritable_paths.find { |unwritable, _failure| unwritable === path.to_s }
      raise WriteFileError.new(path: path, **refused.last) if refused

      super
    end

    # What was written where, for tests that care who owns it.
    def file_attributes(path) = @written_files[path]

    # Every path written, in order.
    def written_paths = @written_files.keys

    # -- Session objects (the admitted launch path) ----------------------------
    #
    # AdmittedPhaseActivity names a session's objects before it creates them and
    # removes them by that name at cleanup. The identity has KubernetesRuntime's
    # shape, namespace/name.

    def session_identity(session)
      "aixle-project-#{session.project_id}/terminal-#{session.route_token}"
    end

    def cleanup_session(id, failed: false)
      @cleaned_sessions << id
      nil
    end

    def session_absent?(id) = @cleaned_sessions.include?(id)

    def read_file(_id, path)
      return nil if @unreadable_paths.include?(path.to_s)

      @fs[path]
    end

    # -- Introspection --------------------------------------------------------

    def resolve_container(container_id)
      return container_id if container_id.is_a?(Handle)

      Handle.new(container_id.to_s)
    end

    def container_identifier(container)
      return nil if container.blank?
      return container if container.is_a?(String)

      container.respond_to?(:id) ? container.id.to_s[0..11] : container.to_s
    end

    def container_status(id)
      key = id.respond_to?(:id) ? id.id.to_s : id.to_s
      status = @container_statuses.fetch(key, @default_container_status)
      raise status if status.is_a?(Exception)

      status
    end

    def container_termination(id)
      key = id.respond_to?(:id) ? id.id.to_s : id.to_s
      @container_terminations.fetch(key) { @container_terminations[nil] }
    end

    def wait_container(_id, _timeout = nil)
      { "StatusCode" => 0 }
    end

    def container_logs(_id, stdout: true, stderr: true)
      { stdout: stdout ? @container_stdout : "", stderr: "" }
    end

    # -- Garbage collection ---------------------------------------------------

    # Seed the objects the runtime is holding. `route_token:` is the key the
    # sweeper reconciles against TerminalSession; `created_at:` is what its
    # minimum-age guard reads. Kinds are handed back in the deletion order the
    # BaseRuntime contract promises.
    def seed_session_resources(route_token:, created_at:, kinds: SESSION_RESOURCE_KINDS, namespace: "aixle-project-1", name_prefix: nil)
      prefix = name_prefix || (route_token.present? ? "terminal-#{route_token}" : "aixle-tool")

      Array(kinds).map do |kind|
        resource = ContainerRuntime::SessionResource.new(
          kind: kind,
          name: "#{prefix}-#{kind.downcase}",
          namespace: namespace,
          route_token: route_token,
          created_at: created_at
        )
        @session_resources << resource
        resource
      end
    end

    # Make one object refuse to be deleted, so callers can exercise the
    # failure-counting path without stubbing the runtime.
    def fail_session_resource_delete(name)
      @undeletable_resource_names << name
    end

    def list_session_resources
      @session_resources.dup
    end

    def delete_session_resource(resource)
      return false if @undeletable_resource_names.include?(resource.name)

      @session_resources.delete(resource)
      @deleted_session_resources << resource
      true
    end

    attr_writer :terminal_auth_reconciliation

    def reconcile_terminal_auth_middlewares
      @terminal_auth_reconciliation || super
    end

    private

    # Command router — maps the handful of shell commands the strategies run to
    # deterministic output backed by the virtual FS (ports StubSupport.resolve_command).
    def command_string(cmd)
      cmd.is_a?(Array) ? cmd.join(" ") : cmd.to_s
    end

    def resolve_command(cmd)
      cmd_str = command_string(cmd)

      return "open\n" if cmd_str.include?("echo 'open'")
      return "0\n" if cmd_str.include?(".agent_done")
      return live_terminal_read(cmd_str) if cmd_str.include?("capture-pane")
      return terminal_clients if cmd_str.include?("tmux list-clients")
      return KIRO_MODEL_CATALOGUE if cmd_str.include?("--list-models")
      return COPILOT_MODEL_CATALOGUE if cmd_str.include?(Agents::CopilotCliAdapter::MODELS_SCRIPT)
      return ANTIGRAVITY_USAGE_ENVELOPE if cmd_str.include?("/usage") && cmd_str.include?("--output-format json")

      if cmd_str.include?("find") && cmd_str.include?("/workspace/outputs")
        return @fs.keys.select { |k| k.start_with?("/workspace/outputs/") }.join("\n")
      end

      if (m = cmd_str.match(/cat\s+(\S+)/))
        return @fs[m[1]] || ""
      end

      ""
    end

    # Expands the collector's declared patterns against the virtual FS, as the
    # container's shell would, and reports each match with its size. A pattern that
    # matches nothing simply contributes no line — which is what the collector then
    # reports as a declaration the image no longer honours.
    def log_listing(cmd_str)
      patterns = cmd_str[/for f in (.+?); do/, 1].to_s.split
      sep = ::Sessions::LogCollector::FIELD_SEPARATOR
      lines = patterns.flat_map { |pattern| @fs.keys.select { |path| File.fnmatch?(pattern, path) }.sort }
                      .uniq
                      .map { |path| "#{path}#{sep}#{@fs[path].to_s.bytesize}" }

      # The collector probes for the in-container redaction filters in the same exec, and
      # answers it from the same virtual FS: an image without them keeps the bounded read.
      marker = ::Sessions::LogCollector::FILTER_MARKER_PATH
      lines << "#{::Sessions::LogCollector::FILTERS_FIELD}#{sep}1" if @fs.key?(marker)

      lines.join("\n")
    end

    # Sessions::LiveLogReader asks for the log's mtime and the pane in one exec,
    # separated by its marker. Honour the same shape here (including the marker
    # when the reader's command carries one) so the reader's parsing is what the
    # test exercises.
    def live_terminal_read(cmd_str)
      pane = @terminal_pane.to_s
      return pane unless cmd_str.include?(::Sessions::LiveLogReader::MARKER)

      mtime = @terminal_log_mtime ? "#{@terminal_log_mtime.to_i}\n" : ""
      "#{mtime}#{::Sessions::LiveLogReader::MARKER}\n#{pane}"
    end

    # The output of Sessions::Snapshot::Command's script: per part, its header, what its
    # fragment printed, and a footer with its exit status. A fragment answers from the same
    # state the separate commands above answer from.
    def snapshot_read(cmd_str)
      marker = cmd_str[/(#{Regexp.escape(::Sessions::Snapshot::Command::MARKER_PREFIX)}\h+__)/, 1]
      sections = cmd_str.scan(/echo '#{Regexp.escape(marker)} (\w+)'; (.*?); s=\$\?;/).map do |name, fragment|
        output, status = snapshot_part(name.to_sym, fragment)
        "#{marker} #{name}\n#{output}\n#{marker} end #{status}\n"
      end
      [ [ sections.join ], [ "" ], 0 ]
    end

    def snapshot_part(name, fragment)
      failure = @exec_failures.find do |f|
        fragment.include?(f[:substring]) && (f[:remaining].nil? || f[:remaining].positive?)
      end
      if failure
        failure[:remaining] -= 1 if failure[:remaining]
        return [ "", failure[:exit_code] ]
      end

      case name
      when :scrollback, :styled_screen then [ @terminal_pane.to_s, 0 ]
      when :log_mtime then @terminal_log_mtime ? [ "#{@terminal_log_mtime.to_i}\n", 0 ] : [ "", 1 ]
      when :clients then [ "#{terminal_clients}\n", 0 ]
      when :bridge then @bridge_status ? [ @bridge_status.to_json, 0 ] : [ "", 1 ]
      when :agent_exit
        dead = @agent_exit
        [ dead ? "1:#{dead[:status]}:#{dead[:signal]}\n#{dead[:pane]}" : "0::\n", 0 ]
      else [ "", 127 ]
      end
    end

    # `date +%s` and then one `#{client_readonly} #{client_activity}` line per client.
    def terminal_clients
      clock = (@terminal_clock || Time.current).to_i
      lines = Array(@terminal_clients).map { |read_only, input_at| "#{read_only ? 1 : 0} #{input_at.to_i}" }
      [ clock, *lines ].join("\n")
    end

    def run_shell(cmd)
      Dir.mktmpdir("fake-shell") do |root|
        @fs.each do |path, content|
          next unless path.start_with?("/home/")

          FileUtils.mkdir_p(File.dirname("#{root}#{path}"))
          File.binwrite("#{root}#{path}", content)
        end
        script = Array(cmd).last.to_s.gsub(%r{(?<=[\s'"])/home/}, "#{root}/home/")
        stdout, stderr, status = Open3.capture3("/bin/sh", "-c", script, binmode: true)
        [ [ stdout.gsub("#{root}/home/", "/home/") ], [ stderr ], status.exitstatus ]
      end
    end

    # -- Per-agent virtual filesystem with realistic fixture data -------------

    # Every absolute-path argument is materialized from #fs into a scratch file, and read
    # back afterwards — or removed from #fs if the script deleted it.
    def run_python(script, args)
      Dir.mktmpdir("fake-runtime") do |dir|
        local = args.each_with_index.to_h do |arg, i|
          arg.start_with?("/") ? [ arg, File.join(dir, "arg#{i}#{File.extname(arg)}") ] : [ arg, arg ]
        end
        local.each { |path, file| File.binwrite(file, @fs[path]) if path != file && @fs.key?(path) }

        stdout, stderr, status = Open3.capture3("python3", "-c", script, *local.values)

        local.each do |path, file|
          next if path == file

          File.exist?(file) ? @fs[path] = File.binread(file) : @fs.delete(path)
        end
        [ [ stdout ], [ stderr ], status.exitstatus ]
      end
    end

    # The bytes written, or nil when the masker failed or the log is not there.
    def run_masker(kind, source, copy)
      return nil unless @fs.key?(source)

      Dir.mktmpdir("fake-masker") do |dir|
        src, dst, list = %w[src dst redact.list].map { |name| File.join(dir, name) }
        File.binwrite(src, @fs[source])
        File.binwrite(list, @fs["/var/log/mitm/redact.list"].to_s)
        stdout, _stderr, status = Open3.capture3(
          { "AIXLE_REDACT_LIST" => list },
          "python3", Rails.root.join("docker/base/logger/aixle_redact.py").to_s, "file", kind, src, dst
        )
        return nil unless status.success? && File.exist?(dst)

        @fs[copy] = File.binread(dst)
        stdout.to_i
      end
    end

    def build_filesystem(agent_type)
      auth = AUTH_CONFIGS.fetch(agent_type)
      log = MITM_LOGS.fetch(agent_type, "")

      fs = {}
      fs[auth[:path]] = auth[:content]
      auth[:extra_files]&.each { |path, content| fs[path] = content }
      fs["/var/log/mitm/http.log"] = log if log.present?
      fs["/tmp/terminal_output.log"] = terminal_output_fixture(agent_type)
      fs["/workspace/outputs/result.md"] = "# Result\n\nGenerated output.\n"
      fs
    end

    def terminal_output_fixture(agent_type)
      case agent_type
      when "claude_code"
        <<~LOG
          ╭─ Claude Code ─────────────────────────────────────────╮
          │                  Welcome back Test User!               │
          ╰───────────────────────────────────────────────────────╯

          > Create two test files with sample content

          I'll create two test files for you.

          ✓ Created file1.txt
          ✓ Created file2.txt

          Total cost: $0.03
          Duration: 8.2s
        LOG
      when "cursor_cli"
        <<~LOG

          Cursor Agent v2026.02.13-41ac335
          /workspace
          (cwd is not a git repository, cursor rules and ignore
          files don't apply)


          Create two test files with sample content


          Creating two test files in /workspace/outputs/.

          ✓ Wrote output/file1.txt (24 bytes)
          ✓ Wrote output/file2.txt (36 bytes)
        LOG
      when "codex"
        <<~LOG

          ╭───────────────────────────────────────╮
          │ >_ OpenAI Codex (v0.104.0)            │
          │                                       │
          │ model:     codex-mini-latest           │
          │ directory: /workspace                  │
          ╰───────────────────────────────────────╯

          > Create two test files with sample content

          Created file1.txt and file2.txt with sample content.
        LOG
      when "gemini_cli"
        <<~LOG
          Gemini CLI v0.1.0
          Model: gemini-2.5-pro

          > Create two test files with sample content

          Done. I created:
          - file1.txt
          - file2.txt
        LOG
      when "grok"
        <<~LOG
          Grok 1.0.3
          model: grok-4.5

          > Create two test files with sample content

          Created file1.txt and file2.txt with sample content.
        LOG
      when "copilot_cli"
        <<~LOG
          Copilot v1.0.108 uses AI. Check for mistakes.

          ❯ Create two test files with sample content

          ● Created file1.txt and file2.txt with sample content.
        LOG
      when "kiro_cli"
        <<~LOG
          kiro-cli 2.20.1

          > Create two test files with sample content

          Created file1.txt and file2.txt with sample content.
        LOG
      else
        "$ agent running\nTask completed.\n"
      end
    end

    AUTH_CONFIGS = {
      "claude_code" => {
        path: "/home/claude/.claude.json",
        content: {
          "oauthAccount" => {
            "accountUuid" => "a1b2c3d4-e5f6-7890-abcd-ef1234567890",
            "emailAddress" => "test@example.com",
            "organizationUuid" => "org-uuid-1234-5678",
            "hasExtraUsageEnabled" => false,
            "displayName" => "Test User",
            "organizationRole" => "admin",
            "workspaceRole" => "workspace_developer",
            "organizationName" => "Test Org"
          },
          "primaryApiKey" => "sk-ant-api03-test-key-placeholder",
          "customApiKeyResponses" => { "approved" => [ "HfZnizK6U3g-test" ], "rejected" => [] },
          "userID" => "0ea9651c48666ae1test"
        }.to_json
      },
      "cursor_cli" => {
        path: "/home/cursor/.config/cursor/auth.json",
        content: {
          "accessToken" => "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhdXRoMHx1c2VyXzAxSlE5TlNQM1k2WUQ4NTlFR1BRUzkyNjlDIiwidGltZSI6IjE3NzAyNDg3MTgiLCJleHAiOjE3NzU0MzI3MTgsInR5cGUiOiJzZXNzaW9uIn0.test-signature",
          "refreshToken" => "eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJzdWIiOiJhdXRoMHx1c2VyXzAxSlE5TlNQIiwidHlwZSI6InJlZnJlc2gifQ.test-refresh-sig"
        }.to_json
      },
      "codex" => {
        path: "/home/codex/.codex/auth.json",
        content: {
          "auth_mode" => "chatgpt",
          "OPENAI_API_KEY" => nil,
          "tokens" => {
            "id_token" => "eyJhbGciOiJSUzI1NiIsImtpZCI6InRlc3Qta2lkIiwidHlwIjoiSldUIn0.test-id-token",
            "access_token" => "eyJhbGciOiJSUzI1NiIsImtpZCI6InRlc3QiLCJ0eXAiOiJKV1QifQ.test-access-token",
            "refresh_token" => "test-codex-refresh-token",
            "account_id" => "user-xxVJrnT5jgBXof5mAWoFlkNo"
          },
          "last_refresh" => Time.now.utc.iso8601
        }.to_json
      },
      "gemini_cli" => {
        path: "/home/gemini/.gemini/settings.json",
        content: {
          "security" => { "auth" => { "selectedType" => "gemini-api-key" } }
        }.to_json,
        extra_files: {
          "/home/gemini/.gemini/gemini-credentials.json" =>
            "9b744f9a5cab60c42a69a50f:04da5baafc2bbc778085937044112f07:2a4afe6a9c8969be3dfa312251b49ef9807b3271175bedacfc2f0f319176956cb144525368f4b9468db780e8d419f6e05ea7881b34370411bd33bdf7b913045dc9f2279f15c5b4bef8933933642f644487b5d141790619784e43c202c64016451d92"
        }
      },
      # Grok CLI writes one file for every login flow: a map of auth scope => entry,
      # with the bearer token under "key".
      "grok" => {
        path: "/home/grok/.grok/auth.json",
        content: {
          "https://accounts.x.ai/sign-in" => {
            "key" => "grok-session-token-placeholder",
            "token_type" => "Bearer"
          }
        }.to_json
      },
      # Kiro CLI keeps its login in a SQLite database rather than a config document,
      # and the adapter stores it as an opaque blob. Two things make this fixture what
      # it is: the file-format header, which is how the adapter recognises the
      # credential, and the token payload's OAuth field names plus the selected profile's
      # state key, which are how both the watcher and #auth_complete? tell a finished
      # login from a database the CLI merely created (see
      # Agents::KiroCliAdapter::AUTH_MARKERS). A fixture without them would be a
      # database from an abandoned login, which correctly saves no credential.
      "kiro_cli" => {
        path: "/home/kiro/.local/share/kiro-cli/data.sqlite3",
        content: "#{Agents::KiroCliAdapter::SQLITE_MAGIC}\x10auth_kv kirocli:odic:token " \
                 '{"access_token":"placeholder","refresh_token":"placeholder"} ' \
                 "state #{Agents::KiroCliAdapter::PROFILE_STATE_KEY} " \
                 '{"arn":"arn:aws:codewhisperer:us-east-1:1:profile/A"}'
      },
      # Antigravity's OAuth token file, written by `agy` on login (see
      # Agents::AntigravityCliAdapter's header comment). The quota probe the
      # cleanup runs reads `/usage` through the command router, not this file.
      "antigravity_cli" => {
        path: "/home/antigravity/.gemini/antigravity-cli/antigravity-oauth-token",
        content: { "token" => { "access_token" => "tok-123", "refresh_token" => "refresh-123" },
                   "auth_method" => "consumer" }.to_json
      },
      # What `copilot login` leaves in config.json with no keychain (1.0.108): the comment
      # lines the CLI writes at the top, the trusted folder seeded before login, and the
      # token stored under both of the keys it uses for one github.com account.
      "copilot_cli" => {
        path: "/home/copilot/.copilot/config.json",
        content: <<~JSONC
          // User settings belong in settings.json.
          // This file is managed automatically.
          {
            "trustedFolders": ["/workspace"],
            "authTokens": {
              "https://github.com:octocat:github": { "token": "gho_copilotplaceholdertoken0000000000" },
              "https://github.com:octocat": { "token": "gho_copilotplaceholdertoken0000000000" }
            },
            "loggedInUsers": [{ "host": "https://github.com", "login": "octocat", "kind": "githubDotCom" }],
            "lastLoggedInUser": { "host": "https://github.com", "login": "octocat" }
          }
        JSONC
      },
      # What /opt/aixle/opencode-login leaves once OpenCode stored a credential: its
      # `opencode auth export`, here of an Anthropic API key.
      "opencode" => {
        path: "/home/opencode/.aixle/opencode-auth.json",
        content: [ { "id" => "cred_01testanthropickey", "integrationID" => "anthropic", "label" => "Anthropic",
                     "active" => true, "value" => { "type" => "key", "key" => "sk-ant-api03-test-key-placeholder" } } ].to_json
      }
    }.freeze

    # docker/copilot-cli/aixle-copilot-models.mjs, trimmed to three entries.
    COPILOT_MODEL_CATALOGUE = {
      "default_model" => "claude-sonnet-5.5",
      "models" => [
        { "id" => "auto", "name" => "Auto", "description" => "Let Copilot pick the best model", "reasoning_efforts" => [] },
        { "id" => "claude-sonnet-5.5", "name" => "Claude Sonnet 5.5", "description" => "Versatile · Medium cost",
          "usage" => "1x", "price_category" => "medium", "enablement" => "enabled",
          "reasoning_efforts" => %w[low medium high xhigh max] },
        { "id" => "gpt-5.3-codex", "name" => "GPT-5.3-Codex", "description" => "Powerful · Medium cost",
          "usage" => "1x", "price_category" => "medium", "enablement" => "enabled",
          "reasoning_efforts" => %w[low medium high xhigh] }
      ]
    }.to_json

    # `kiro-cli --v3 chat --list-models --format json`, trimmed to three entries and
    # keeping the CLI's snake_case field names — which differ from the CodeWhisperer
    # API's camelCase, and that difference is the point of the fixture.
    KIRO_MODEL_CATALOGUE = {
      "models" => [
        { "model_name" => "auto", "model_id" => "auto", "description" => "Models chosen by task",
          "context_window_tokens" => 1_000_000, "rate_multiplier" => 1.0, "rate_unit" => "Credit" },
        { "model_name" => "claude-opus-5", "model_id" => "claude-opus-5", "description" => "Claude Opus 5",
          "context_window_tokens" => 1_000_000, "rate_multiplier" => 2.2, "rate_unit" => "Credit" },
        { "model_name" => "qwen3-coder-next", "model_id" => "qwen3-coder-next", "description" => "Qwen3 Coder Next",
          "context_window_tokens" => 256_000, "rate_multiplier" => 0.05, "rate_unit" => "Credit" }
      ],
      "default_model" => "auto"
    }.to_json

    # A real `agy -p /usage --output-format json` success envelope, captured on
    # agy 1.5.9. Note `num_turns: 0` and the zeroed `usage` — the probe spends no
    # model turn. Each group carries one weekly bucket, so the group name is the
    # label the adapter surfaces.
    ANTIGRAVITY_USAGE_ENVELOPE = {
      "conversation_id" => "",
      "status" => "SUCCESS",
      "response" => "Gemini Models\tWeekly Limit Remaining\t100%\t2026-11-23T00:49:24Z\n" \
                    "Claude and GPT models\tWeekly Limit Remaining\t100%\t2026-11-23T00:49:24Z\n",
      "duration_seconds" => 0,
      "num_turns" => 0,
      "usage" => { "input_tokens" => 0, "output_tokens" => 0, "thinking_tokens" => 0,
                   "cache_read_tokens" => 0, "total_tokens" => 0 },
      "command" => {
        "name" => "usage",
        "data" => {
          "description" => "Within each group, models share a weekly limit. Quota is consumed " \
                          "proportionally to the cost of the tokens.",
          "groups" => [
            {
              "name" => "Gemini Models",
              "description" => "Models within this group: Gemini 3.8 Flash",
              "buckets" => [
                { "id" => "gemini-weekly", "name" => "Weekly Limit Remaining", "window" => "weekly",
                  "remaining_fraction" => 1, "reset_time" => "2026-11-23T00:49:24Z" }
              ]
            },
            {
              "name" => "Claude and GPT models",
              "description" => "Models within this group: Claude Sonnet 4.6, Claude Opus 4.6, GPT-OSS 120B",
              "buckets" => [
                { "id" => "3p-weekly", "name" => "Weekly Limit Remaining", "window" => "weekly",
                  "remaining_fraction" => 1, "reset_time" => "2026-11-23T00:49:24Z" }
              ]
            }
          ]
        }
      }
    }.to_json

    MITM_LOGS = {
      "claude_code" => "",
      "gemini_cli" => "",
      "grok" => "",
      "kiro_cli" => "",
      "copilot_cli" => "",
      "cursor_cli" => [
        { _source: "http2-logger", direction: "request", scheme: "https", method: "POST",
          host: "api2.cursor.sh", port: 443,
          path: "/agent.v1.AgentService/Run",
          url: "https://api2.cursor.sh/agent.v1.AgentService/Run",
          ts: Time.now.utc.iso8601(6),
          headers: {
            "accept-encoding" => "gzip,br",
            "authorization" => "Bearer eyJhbGciOiJIUzI1NiJ9.test-token",
            "connect-protocol-version" => "1",
            "content-type" => "application/proto",
            "user-agent" => "connect-es/1.6.1",
            "x-cursor-client-type" => "cli",
            "x-cursor-client-version" => "cli-2026.02.13-41ac335",
            "x-ghost-mode" => "true",
            "x-request-id" => "f3b82c20-18aa-4f88-ba0d-c7036521f1e2"
          },
          content_length: 42, body_encoding: "text", body_truncated: false },
        { _source: "http2-logger", direction: "response", status_code: 200,
          host: "api2.cursor.sh",
          path: "/agent.v1.AgentService/Run",
          url: "https://api2.cursor.sh/agent.v1.AgentService/Run",
          ts: (Time.now.utc + 12.5).iso8601(6),
          headers: {
            "Date" => Time.now.utc.httpdate,
            "Content-Type" => "application/proto",
            "Connection" => "close",
            "vary" => "Origin",
            "access-control-allow-credentials" => "true",
            "x-request-id" => "f3b82c20-18aa-4f88-ba0d-c7036521f1e2"
          },
          content_length: 0, body_encoding: "text", body_truncated: false }
      ].map(&:to_json).join("\n") + "\n",
      "codex" => [
        { direction: "request", scheme: "https", method: "GET",
          host: "chatgpt.com", port: 443,
          path: "/backend-api/codex/models?client_version=0.104.0",
          url: "https://chatgpt.com/backend-api/codex/models?client_version=0.104.0",
          ts: Time.now.utc.iso8601(6),
          headers: {
            "version" => "0.104.0",
            "authorization" => "Bearer eyJhbGciOiJSUzI1NiJ9.test-codex-bearer",
            "user-agent" => "codex_cli_rs/0.104.0 (Debian 12.0.0; aarch64) xterm-256color"
          },
          content_length: 0, body_encoding: "text", body_truncated: false },
        { direction: "response", status_code: 200,
          host: "chatgpt.com",
          path: "/backend-api/codex/responses",
          url: "https://chatgpt.com/backend-api/codex/responses",
          ts: (Time.now.utc + 2.3).iso8601(6),
          headers: {
            "Date" => Time.now.utc.httpdate,
            "Content-Type" => "text/event-stream",
            "Connection" => "keep-alive",
            "Server" => "cloudflare",
            "x-oai-request-id" => "f4935b8a-2704-439f-8905-09f00f4aeee1"
          },
          content_length: 0, body_encoding: "text", body_truncated: false,
          body: [
            '{"type":"response.created","response":{"id":"resp_test123","model":"codex-mini-latest","status":"in_progress"}}',
            '{"type":"response.output_item.added","output_index":0,"item":{"type":"message","role":"assistant"}}',
            '{"type":"response.completed","response":{"id":"resp_test123","model":"codex-mini-latest","status":"completed",' \
            '"usage":{"input_tokens":1547,"output_tokens":832,"total_tokens":2379,"cached_tokens":512,"reasoning_tokens":128}}}'
          ].join("\n") }
      ].map(&:to_json).join("\n") + "\n"
    }.freeze
  end
end
