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

  # Files outside adapters/ that may name a runner type, each with its reason (§10).
  TYPE_CHECK_ALLOWLIST = {
    "app/services/runners/adapter.rb" => "the registry maps a type to its adapter class",
    "app/services/runners/core/management.rb" => "the form lists the types the registry has, and the save checks a type's presence, not its value",
    "app/controllers/web/company/runners_controller.rb" => "passes the form's list of types to the page",
    "app/controllers/web/company/projects/runners_controller.rb" => "passes the form's list of types to the page",
    "app/controllers/web/company/projects/skills_controller.rb" => "a skill's own `manual?`, not a runner type"
  }.freeze

  # Code outside app/services/runners that may publish a relay signal, each with its reason.
  SIGNAL_ALLOWLIST = {
    "app/services/sessions/lifecycle.rb" => "the sessions' owner publishes session_ended after the commit of a session's " \
                                            "change (D17, runner-layers.md §7.1 rule 7)"
  }.freeze

  test "the infrastructure calls neither the core nor an adapter" do
    offenders = scan("#{ROOT}/infrastructure") { |code| code.match?(/\bCore::|\bAdapters::|\bAdapter\.for\b/) }

    assert_empty offenders, layer_message("Infrastructure code references a layer above it", offenders)
  end

  test "an adapter calls no core module and no runtime" do
    offenders = scan("#{ROOT}/adapters") do |code|
      code.match?(/\bCore::|\bRunnerRuntime\b|ContainerRuntime\.for_session/) ||
        code.gsub(/Coder::(Core|Holder)\b/, "").match?(/\bCoder::/)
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

  test "no runner code schedules work in a hook" do
    hooks = /\bafter_commit\b|\bafter_rollback\b|after_all_transactions_commit/
    files = %W[#{ROOT} app/models/runner.rb app/models/runner_environment.rb app/models/runner_operation.rb
               app/models/runner_credential.rb app/state_machines/runner_state_machine.rb
               app/state_machines/runner_environment_state_machine.rb]
    offenders = files.flat_map { |path| scan(path) { |code| code.match?(hooks) || code.match?(/\bafter_save\b/) } }

    assert_empty offenders, layer_message("Runner code schedules work in a hook: run the step after the transaction instead", offenders)
  end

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

  test "the scan sees what it looks for" do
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

  def relative(path) = Pathname(path).relative_path_from(Rails.root).to_s

  def layer_message(what, offenders)
    "#{what} (docs/design/agent-runtimes/runner-layers.md §3, §7, §10):\n#{offenders.join("\n")}"
  end
end
