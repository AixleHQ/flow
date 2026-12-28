# frozen_string_literal: true

module ContainerStrategies
  # CustomToolStrategy — for custom (user-created) tools.
  # Inherits lifecycle from ToolStrategy, provides tool-specific data resolution.
  #
  # Tool files are written into the container once it is up, and the command
  # waits for them behind a start gate: a Kubernetes pod runs its command the
  # moment it is created, so "write before start" is not something every runtime
  # can offer. Works with both text and binary files uniformly.
  #
  # Security: sandboxed (no bind mounts, no docker socket, resource-limited).
  # Output: stdout/stderr only — no file collection from container.
  class CustomToolStrategy < ToolStrategy
    # Set by Tools::CallExecutor in place of a GitHub token: the token is minted
    # here, inside the activity, so it never rides in the workflow input.
    REPOSITORY_REFERENCE = "__aixle_repository_id"
    START_GATE = "/tmp/.aixle-tool-start"
    GATE_STATUS_CHECKS = 6
    GATE_STATUS_INTERVAL = 1
    GATE_EXEC_TIMEOUT = 5
    PLACEHOLDER = /\{\{([^{}]+)\}\}/
    # A here-document or a command substitution changes how the shell reads quotes
    # inside it, which a scan for quotes cannot follow.
    UNTRACKED = /<<|\$\(|`/
    # A value made only of these reads the same to the shell wherever it is written.
    PLAIN_WORD = %r{\A[A-Za-z0-9@%+=:,./_-]*\z}

    # The tool image's own fault, which its owner fixes: PhaseActivity keeps it out of Sentry.
    class ImageNotWritable < ContainerRuntime::WriteFileError
      def initialize(error, working_dir:)
        @working_dir = working_dir
        super(path: error.path, exit_code: error.exit_code, reason: error.reason)
      end

      private

      def build_message
        directory = File.dirname(path)
        "#{super}. The tool image runs as a user that cannot write #{directory}: create it in the image and give " \
          "#{@working_dir} to that user (for example, RUN mkdir -p #{directory} && chown -R <user> #{@working_dir})."
      end
    end

    def before_create_container(**)
      tool = input[:tool]
      raise ArgumentError, "Tool requires docker_image" if tool.docker_image.blank?
      pin_image_digest!(tool)
      super
    end

    # Digest-pinned once resolved: a mutable tag (":latest") can't silently
    # swap the code a published tool runs. The pin resets when the user
    # legitimately changes docker_image (Tool#reset_image_digest).
    def resolve_image
      tool = input[:tool]
      tool.docker_image_digest.presence || tool.docker_image
    end
    def build_working_dir = "/workspace"

    def build_cmd
      command = interpolate_command(input[:tool].command.presence || "/bin/sh", parameters)
      return [ "/bin/sh", "-c", command ] unless stages_files?

      [ "/bin/sh", "-c",
        "until [ -e #{START_GATE} ]; do sleep 0.2 2>/dev/null || sleep 1; done; exec /bin/sh -c #{Shellwords.escape(command)}" ]
    end

    def start_container(container_id:, **)
      super
      return {} unless stages_files?

      runtime.wait_for_ready(resolve_container(container_id))
      store_tool_files(container_id)
      open_start_gate(container_id)

      {}
    end

    def build_env_vars
      env = {}
      parameters.each { |k, v| env[legacy_variable(k)] = v.to_s }
      env.merge!(resolve_config_items)
      parameters.each { |k, v| env[placeholder_variable(k)] = v.to_s }
      inject_project_env(env)
      super + env.map { |k, v| "#{k}=#{v}" }
    end

    def build_labels
      tool = input[:tool]
      { "aixle.type" => "tool_execution",
        "aixle.tool_id" => tool.id.to_s,
        "aixle.tool_name" => tool.name }
    end

    def build_host_config = build_host_config_with_limits

    private

    def parameters
      @parameters ||= with_repository_credential((input[:parameters] || {}).to_h.stringify_keys)
    end

    # The repository is re-resolved through the session the call came from, so
    # it still has to be attached when the container is actually created, and
    # the token is narrowed to that one repository.
    def with_repository_credential(params)
      repository_id = params.delete(REPOSITORY_REFERENCE)
      return params if repository_id.blank?

      session = ToolResult.find_by(id: input[:tool_result_id])&.terminal_session
      repository = session&.repositories&.find_by(id: repository_id)
      raise ArgumentError, "Repository #{repository_id} is not attached to this session" unless repository&.integration&.github?

      token = Github::TokenService.new(repository.integration)
                                  .generate_installation_token(repositories: [ repository.repo_name ])
      params.merge("GITHUB_TOKEN" => token)
    end

    # Best-effort: resolve the pulled image's repo digest and store it on the
    # tool row (update_columns on purpose — a digest stamp is not a definition
    # change). Runs where Docker is actually reachable (the Temporal worker),
    # never blocks execution on failure.
    def pin_image_digest!(tool)
      return if tool.docker_image_digest.present?

      digest = runtime.image_digest(tool.docker_image)
      tool.update_columns(docker_image_digest: digest) if digest.present?
    rescue StandardError => e
      Rails.logger.warn("[CustomToolStrategy] image digest pin skipped for tool ##{tool.id}: #{e.message}")
    end

    # A placeholder becomes a reference to a variable of the tool's process, never
    # the value: the shell does not parse what a variable expands to, so an argument
    # cannot end the command and start another. Inside single quotes nothing
    # expands, so the reference steps out of them and back. Where the quotes cannot
    # be followed (UNTRACKED), only a plain word is written in, as it is.
    def interpolate_command(template, params)
      return interpolate_plain_words(template, params) if outside_single_quotes(template).match?(UNTRACKED)

      scanner = StringScanner.new(template)
      command = +""
      quote = nil
      until scanner.eos?
        if scanner.scan(PLACEHOLDER)
          command << (params.key?(scanner[1]) ? placeholder_reference(scanner[1], quote) : scanner.matched)
        elsif (quote.nil? && word_start?(command) && scanner.scan(/#[^\n]*/)) || (quote != "'" && scanner.scan(/\\./m))
          command << scanner.matched
        else
          char = scanner.getch
          quote = quote.nil? ? char : (quote == char ? nil : quote) if char == "'" || char == '"'
          command << char
        end
      end
      command
    end

    def interpolate_plain_words(template, params)
      template.gsub(PLACEHOLDER) do |placeholder|
        key = Regexp.last_match(1)
        next placeholder unless params.key?(key)

        value = params[key].to_s
        next value if value.match?(PLAIN_WORD)

        raise ArgumentError, "#{key} holds characters the shell would read, and this tool's command has a " \
                             "here-document or a command substitution, where {{#{key}}} can take only a plain word. " \
                             "Write \"$#{legacy_variable(key)}\" in the command instead"
      end
    end

    def outside_single_quotes(template) = template.gsub(/'[^']*'/, "")

    # A `#` starts a comment only where a word would start.
    def word_start?(command) = command.empty? || command[-1].match?(/[\s;&|()<>]/)

    def placeholder_reference(key, quote)
      reference = "${#{placeholder_variable(key)}}"
      quote == "'" ? %('"#{reference}"') : reference
    end

    # Every character outside [A-Za-z0-9] is written as its code, so two parameter
    # names never share a variable.
    def placeholder_variable(key)
      "AIXLE_ARG_#{key.to_s.gsub(/[^A-Za-z0-9]/) { |char| format('_%02X', char.ord) }}"
    end

    def legacy_variable(key) = key.to_s.upcase.gsub(/[^A-Z0-9_]/, "_")

    def stages_files?
      input[:tool].tool_files.any?
    end

    # The gate can open although its write fails when only the answer was lost. The command
    # has then started, or already ended, and #exec waits for it and collects its result:
    # failing the call here would drop its output and invite a second run of the command.
    # An exit code proves nothing either: a second write is killed when the command ends
    # the container.
    def open_start_gate(container_id)
      runtime.write_file!(container_id, START_GATE, "")
    rescue ContainerRuntime::WriteFileError => e
      raise unless gate_opened?(container_id)

      Rails.logger.warn("[CustomToolStrategy] #{e.message}, but the command has started or ended: collecting its result")
    end

    # Polled because Kubernetes records that a pod has ended a moment after its command has.
    def gate_opened?(container_id)
      GATE_STATUS_CHECKS.times do |check|
        sleep input.fetch(:gate_status_interval, GATE_STATUS_INTERVAL) if check.positive?
        return true if runtime.container_status(container_id) == :terminated || gate_present?(container_id)
      end
      false
    end

    # Asks for a word on stdout: an exec whose stream was cut reads as exit 0.
    def gate_present?(container_id)
      stdout, = runtime.exec(container_id, [ "/bin/sh", "-c", "[ -e #{START_GATE} ] && echo open" ],
                             stdout: true, stderr: true, timeout: GATE_EXEC_TIMEOUT)
      Array(stdout).join.strip == "open"
    rescue StandardError => e
      raise if Temporalio::Error.canceled?(e)

      false
    end

    # A file that did not land fails the run here, not as a confusing error from
    # the tool's own command later.
    def store_tool_files(container_id)
      input[:tool].tool_files.each do |tf|
        content = tf.binary? ? verified_bytes(tf) : (tf.content || "")
        mode = executable_path?(tf.path) ? 0o755 : 0o644
        runtime.write_file!(container_id, tf.path, content, mode: mode)
      end
    rescue ContainerRuntime::WriteFileError => e
      raise ImageNotWritable.new(e, working_dir: build_working_dir) if e.permission_denied? && e.path.to_s.start_with?("#{build_working_dir}/")

      raise
    end

    def verified_bytes(tool_file)
      bytes = tool_file.file.download.read
      expected = tool_file.file.metadata["sha256"]
      return bytes if expected.nil? || Digest::SHA256.hexdigest(bytes) == expected

      raise "#{tool_file.path} does not match the checksum taken when it was uploaded; upload the file again"
    end

    def executable_path?(path)
      ext = File.extname(path).downcase
      ext.empty? || %w[.sh .bash .py .rb .pl].include?(ext)
    end

    def resolve_config_items
      tool = input[:tool]
      project = input[:project]
      return {} if tool.required_config_items.blank?

      company = project&.company || tool.scope
      tool.required_config_items.each_with_object({}) do |name, env_vars|
        config_item = find_config_item(name, project, company)
        next unless config_item
        env_vars[name.upcase.gsub(/[^A-Z0-9_]/, "_")] = config_item.decrypted_value
      end
    end

    def find_config_item(name, project, company)
      if project
        ConfigItem.find_by(name: name, scope: project) || ConfigItem.find_by(name: name, scope: company)
      else
        ConfigItem.find_by(name: name, scope: company)
      end
    end

    def inject_project_env(env)
      if (project = input[:project])
        env["AIXLE_PROJECT_ID"] = project.id.to_s
        env["AIXLE_PROJECT_NAME"] = project.name
      end
    end
  end
end
