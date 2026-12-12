# frozen_string_literal: true

require "test_helper"

# The layers of app/services/runners (docs/design/agent-runtimes/runner-layers.md §3,
# §7.1, §10, §12.5), checked by reading the source with comments and string literals
# stripped: entry points call the core, the core calls the adapters and the
# infrastructure, the adapters call only the infrastructure, and the infrastructure
# calls nothing above it. Nothing outside an adapter decides by runner type, and no
# runner code schedules work in a hook.
#
# It is a source scan, so it is a heuristic: a constant reached through a variable is
# not seen. Code review is the second guard.
class Runners::LayeringTest < ActiveSupport::TestCase
  ROOT = "app/services/runners"
  CORE_MODULES = %w[Allocation Registration Selection Management].freeze

  # A `Runners::` constant, not one inside another namespace (`Web::Company::Runners::…`).
  OUTSIDE_REFERENCE = /(?<!\w::)(?<!\w)(Runners(?:::[A-Z]\w*)+)/

  # Files outside adapters/ that may name a runner type, each with its reason (§10).
  TYPE_CHECK_ALLOWLIST = {
    "app/services/runners/adapter.rb" => "the registry maps a type to its adapter class",
    "app/services/runners/core/management.rb" => "the form lists the types the registry has, and the save checks a type's presence, not its value",
    "app/controllers/web/company/runners_controller.rb" => "passes the form's list of types to the page",
    "app/controllers/web/company/projects/runners_controller.rb" => "passes the form's list of types to the page",
    "app/controllers/web/company/projects/skills_controller.rb" => "a skill's own `manual?`, not a runner type"
  }.freeze

  # What code outside app/services/runners may reference besides `Runners::Interface`
  # (the one public module), each with its reason. A `Runners::` constant that is not
  # `Interface`, `Errors`, `Reasons` or one of these is a layer behind the interface.
  PUBLIC_MODULES = %w[Interface Errors Reasons].freeze
  OUTSIDE_ALLOWLIST = {
    "Runners::Adapter::ReleaseContext" => "the values the container runtime hands a release (how the session ended, its image, " \
                                          "its deadline): data the runtime builds and the core passes on",
    "Runners::Infrastructure::Credentials::Refused" => "the error the gateway maps to a status, and the page maps to a message",
    "Runners::Infrastructure::Gateway::ResultUploads::Unreadable" => "the error the runtime maps to an op's `upload_errors`",
    "Runners::Infrastructure::ConfigSchema" => "the pure checks of a runner's config, which `Runner`'s validations call " \
                                               "(a model validation has no entry point of its own to go through)"
  }.freeze

  test "the infrastructure calls neither the core nor an adapter" do
    offenders = scan("#{ROOT}/infrastructure") { |code| code.match?(/\bCore::|\bAdapters::|\bAdapter\.for\b/) }

    assert_empty offenders, layer_message("Infrastructure code references a layer above it", offenders)
  end

  test "an adapter calls no core module and no runtime" do
    offenders = scan("#{ROOT}/adapters") do |code|
      code.match?(/\bCore::|\bRunnerRuntime\b|ContainerRuntime\.for_session/) ||
        code.gsub(/Coder::(Interface|Holder|Errors)\b/, "").match?(/\bCoder::/)
    end

    assert_empty offenders, layer_message("An adapter references a layer above it", offenders)
  end

  test "a core module calls no other core module" do
    offenders = Rails.root.glob("#{ROOT}/core/*.rb").flat_map do |path|
      own = path.basename(".rb").to_s.camelize
      others = CORE_MODULES - [ own ]
      lines(path).filter_map do |number, code|
        "#{relative(path)}:#{number}: #{code.strip}" if code.match?(/\b(?:#{others.join('|')})\b/)
      end
    end

    assert_empty offenders, layer_message("A core module references another one: what two share goes down to the infrastructure", offenders)
  end

  test "no code outside an adapter decides by runner type" do
    pattern = /\brunner_type\b|\bmanual\?|\bcoder\?|\borigin_(?:allocated|registered)\?/
    scanned = %W[#{ROOT} app/controllers app/temporal app/services/container_runtime]
    offenders = scanned.flat_map { |dir| scan(dir) { |code| code.match?(pattern) } }
                       .reject { |line| line.start_with?("#{ROOT}/adapters/") }
                       .reject { |line| TYPE_CHECK_ALLOWLIST.key?(line.split(":").first) }

    assert_empty offenders, layer_message("Code outside adapters/ checks a runner type", offenders)
  end

  # A read of a runner's or a session's execution mode: `host_mode?`, `host_session?`, `HostMode.*`,
  # or the `execution_mode` config key.
  EXECUTION_MODE_READ = /\bhost_mode\?|\bhost_session\?|\bHostMode\b|\bconfig(?:\.to_h)?(?:\[|\.dig\(|\.fetch\()\s*(?::execution_mode|["']execution_mode["'])|ConfigSchema\.value\([^)]*["']execution_mode["']/

  test "no code outside app/services/runners reads a runner's execution mode" do
    assert_empty execution_mode_reads, layer_message("Code outside app/services/runners reads a runner's execution mode: ask Runners::Interface", execution_mode_reads)
  end

  test "the execution mode scan finds a read outside app/services/runners" do
    assert_match(EXECUTION_MODE_READ, "session.runner&.host_mode?")
    assert_match(EXECUTION_MODE_READ, "Runners::Interface.host_session?(session)")
    assert_match(EXECUTION_MODE_READ, "Runners::Infrastructure::Gateway::HostMode.session?(session)")
    assert_match(EXECUTION_MODE_READ, "HostMode.enabled?(runner)")
    assert_match(EXECUTION_MODE_READ, %(runner.config["execution_mode"] == "host"))
    assert_match(EXECUTION_MODE_READ, %(runner.config.to_h["execution_mode"]))
    assert_match(EXECUTION_MODE_READ, %(runner.config.dig("execution_mode")))
    assert_match(EXECUTION_MODE_READ, %(runner.config.to_h.dig("execution_mode")))
    assert_match(EXECUTION_MODE_READ, %(runner.config.fetch("execution_mode", "container")))
    assert_match(EXECUTION_MODE_READ, %(runner.config.to_h.fetch("execution_mode")))
    assert_match(EXECUTION_MODE_READ, %(runner.config[:execution_mode]))
    assert_match(EXECUTION_MODE_READ, %(runner.config.to_h[:execution_mode]))
    assert_match(EXECUTION_MODE_READ, %(Runners::Infrastructure::ConfigSchema.value(config, "execution_mode")))
    assert_no_match(EXECUTION_MODE_READ, %(tool.execution_mode.app?))

    Dir.mktmpdir do |dir|
      FileUtils.mkdir_p("#{dir}/app/services/container_runtime")
      File.write("#{dir}/app/services/container_runtime/leaky.rb", "x = session.runner&.host_mode? # a read\n")
      File.write("#{dir}/app/services/container_runtime/clean.rb", "# host_mode? in a comment\nx = Runners::Interface.session_pane_shell(s)\n")

      found = execution_mode_reads(root: Pathname(dir))

      assert_equal [ "app/services/container_runtime/leaky.rb:1" ], found.map { |line| line.split(": ").first }
    end
  end

  test "no runner code schedules work in a hook" do
    hooks = /\bafter_commit\b|\bafter_rollback\b|after_all_transactions_commit/
    files = %W[#{ROOT} app/models/runner.rb app/models/runner_environment.rb app/models/runner_operation.rb
               app/models/runner_credential.rb app/state_machines/runner_state_machine.rb
               app/state_machines/runner_environment_state_machine.rb]
    offenders = files.flat_map { |path| scan(path) { |code| code.match?(hooks) || code.match?(/\bafter_save\b/) } }

    assert_empty offenders, layer_message("Runner code schedules work in a hook: run the step after the transaction instead", offenders)
  end

  # Code that may publish a relay signal besides the core and the adapters, each with its reason.
  SIGNAL_ALLOWLIST = {
    "app/services/runners/adapter.rb" => "the base of the adapters: `finish_leaving!` and `let_go!` are the one place the " \
                                         "signal that follows a state change is written",
    "app/services/runners/interface.rb" => "delegates `session_ended`, which the sessions' owner publishes after the commit " \
                                           "of a session's change (D17, runner-layers.md §7.1 rule 7)"
  }.freeze

  test "relay signals are published by the core and the adapters only" do
    offenders = scan("app") { |code| code.match?(/\bRelay::Signals\./) }
                .reject { |line| line.start_with?("#{ROOT}/core/", "#{ROOT}/adapters/") }
                .reject { |line| SIGNAL_ALLOWLIST.key?(line.split(":").first) }

    assert_empty offenders, layer_message("A relay signal is published outside the core and the adapters", offenders)
  end

  test "only Store::Locks locks a runner row" do
    offenders = scan(ROOT) { |code| code.match?(/\bRunner\.lock\b|\brunner\.(?:lock!|with_lock)\b/) }
                .reject { |line| line.start_with?("#{ROOT}/infrastructure/store/locks.rb") }

    assert_empty offenders, layer_message("A runner row is locked outside Infrastructure::Store::Locks", offenders)
  end

  test "outside app/services/runners, code references the interface and the allowlist only" do
    offenders = %w[app config lib].flat_map do |dir|
      Rails.root.glob("#{dir}/**/*.rb").flat_map do |path|
        file = relative(path)
        next [] if file.start_with?("#{ROOT}/", "app/frontend/")

        lines(path).filter_map do |number, code|
          constants = code.scan(OUTSIDE_REFERENCE).map { |match| match.first }
          offending = constants.reject { |name| public_reference?(name) }
          "#{file}:#{number}: #{offending.join(', ')}" if offending.any?
        end
      end
    end

    assert_empty offenders, layer_message("Code outside app/services/runners references a layer behind Runners::Interface", offenders)
  end

  test "the interface only delegates: each method is one call into a layer behind it" do
    offenders = lines(Rails.root.join("#{ROOT}/interface.rb")).filter_map do |number, code|
      next unless code.match?(/^\s*def /)

      "#{ROOT}/interface.rb:#{number}: #{code.strip}" unless code.match?(/^\s*def [\w?!]+(?:\([^)]*\))? = (?:Core|Infrastructure)::[\w:]+(?:\.[\w?!]+)*(?:\(.*\))?\s*$/)
    end

    assert_empty offenders, layer_message("Runners::Interface holds more than a delegation", offenders)
  end

  test "every allowlisted reference outside the runners is used" do
    code = %w[app config lib].flat_map { |dir| Rails.root.glob("#{dir}/**/*.rb") }
                            .reject { |path| relative(path).start_with?("#{ROOT}/", "app/frontend/") }
                            .map { |path| lines(path).map(&:last).join("\n") }.join("\n")

    unused = OUTSIDE_ALLOWLIST.keys.reject { |name| code.include?(name) }

    assert_empty unused, "These entries of OUTSIDE_ALLOWLIST are not referenced any more: remove them"
  end

  test "the scan sees what it looks for" do
    assert_equal [ "Runners::Core::Allocation" ], strip("Runners::Core::Allocation.acquire!(s)").scan(OUTSIDE_REFERENCE).map(&:first)
    assert_equal [ "Runners::Interface" ], strip("::Runners::Interface.x").scan(OUTSIDE_REFERENCE).map(&:first)
    assert_empty strip("Web::Company::Runners::MachinesController").scan(OUTSIDE_REFERENCE)

    assert_match(/\bCore::/, strip(%(x = Core::Allocation.acquire!(s) # "Core::" in a comment)))
    assert_no_match(/\bCore::/, strip(%(log("[Runners::Core::Allocation]") # Core::Allocation)))
  end

  private

  def scan(path, &matches)
    files = File.directory?(Rails.root.join(path)) ? Rails.root.glob("#{path}/**/*.rb") : [ Rails.root.join(path) ]
    files.flat_map do |file|
      lines(file).filter_map { |number, code| "#{relative(file)}:#{number}: #{code.strip}" if matches.call(code) }
    end
  end

  def execution_mode_reads(root: Rails.root)
    %w[app config lib].flat_map { |dir| root.glob("#{dir}/**/*.rb") }.flat_map do |path|
      file = path.relative_path_from(root).to_s
      next [] if file.start_with?("#{ROOT}/", "app/frontend/")

      File.readlines(path).each_with_index.filter_map do |line, index|
        code = line.sub(/(?<!["'])#(?!\{).*/, "")
        "#{file}:#{index + 1}: #{line.strip}" if code.match?(EXECUTION_MODE_READ)
      end
    end
  end

  # Each line with its comment and its string literals removed.
  def lines(path)
    File.readlines(path).each_with_index.filter_map do |line, index|
      code = strip(line)
      [ index + 1, code ] unless code.strip.empty?
    end
  end

  def strip(line)
    line.gsub(/"(?:[^"\\]|\\.)*"|'(?:[^'\\]|\\.)*'/, '""').sub(/#.*/, "")
  end

  def public_reference?(name)
    PUBLIC_MODULES.include?(name.split("::")[1]) || OUTSIDE_ALLOWLIST.keys.any? { |allowed| name == allowed || name.start_with?("#{allowed}::") }
  end

  def relative(path) = Pathname(path).relative_path_from(Rails.root).to_s

  def layer_message(what, offenders)
    "#{what} (docs/design/agent-runtimes/runner-layers.md §3, §7, §10):\n#{offenders.join("\n")}"
  end
end
