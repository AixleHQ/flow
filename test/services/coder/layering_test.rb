# frozen_string_literal: true

require "test_helper"

# The layers of app/services/coder (docs/design/agent-runtimes/runner-layers.md §11),
# checked by reading the source with comments and string literals stripped: entry points
# call `Coder::Interface`, which delegates to the core, the core calls the infrastructure,
# and the infrastructure calls nothing above it. Nothing in the Coder services knows runners, and no work is scheduled in a hook.
#
# It is a source scan, so it is a heuristic: a constant reached through a variable is
# not seen. Code review is the second guard.
class Coder::LayeringTest < ActiveSupport::TestCase
  ROOT = "app/services/coder"
  CORE_MODULES = %w[Allocator Commands DeadWorkspaceReaper IntegrationService].freeze
  ERROR_CLASSES = %w[
    OperationError QuotaError ExhaustedError ConfigurationError AuthenticationError
    LockNotAcquired CommandError RepoBootstrapError IntegrationConfigurationError IntegrationConnectionError
  ].freeze
  # A class of the same name that is not one of Coder::Errors, with its reason.
  # Empty: the connect form's errors are `Coder::Errors::IntegrationConfigurationError`
  # and `IntegrationConnectionError`.
  SAME_NAME_ALLOWLIST = {}.freeze

  # What code outside the Coder services may name: the interface, the holder and the errors.
  PUBLIC_SURFACE = %w[Interface Holder Errors].freeze
  # Where the entry points live. Anything else outside ROOT is not scanned.
  ENTRY_POINT_PATHS = %w[app lib config].freeze
  # Files outside ROOT that may name something else in `Coder`, each with its reason.
  # Empty: a name that is only an unrelated namespace (`Activities::Coder`, the jobs'
  # `Coder` module) is not a reference to the services and does not match.
  OUTSIDE_ALLOWLIST = {}.freeze
  # A line of the interface: a method that is one call into the core or the infrastructure.
  INTERFACE_LINE = /\A(?:module (?:Coder|Interface)|module_function|end|def \w+[?!]?(?:\([^)]*\))? = (?:Core|Infrastructure)::[\w:]+(?:\.\w+[?!]?)?(?:\([^)]*\))?(?:\.\w+[?!]?(?:\([^)]*\))?)?(?: \{[^}]*\})?)\z/
  # `Coder::` followed by anything but the public surface. A `Coder` that follows another
  # namespace (`Activities::Coder`) is that namespace's own, not the services.
  OUTSIDE_REFERENCE = /(?<![A-Za-z]::)\bCoder::(?!(?:#{PUBLIC_SURFACE.join('|')})\b)[A-Z]\w*/

  test "the infrastructure does not reference the core" do
    offenders = scan("#{ROOT}/infrastructure") { |code| code.match?(/\bCore\b|\b(?:#{CORE_MODULES.join('|')})\b/) }

    assert_empty offenders, layer_message("Infrastructure code references the core", offenders)
  end

  test "a core module does not reference another core module" do
    offenders = Rails.root.glob("#{ROOT}/core/*.rb").flat_map do |path|
      own = path.basename(".rb").to_s.camelize
      others = CORE_MODULES - [ own ]
      lines(path).filter_map do |number, code|
        "#{relative(path)}:#{number}: #{code.strip}" if code.match?(/\b(?:#{others.join('|')})\b/)
      end
    end

    assert_empty offenders, layer_message("A core module references another one: what two share goes down to the infrastructure", offenders)
  end

  test "nothing in the Coder services references Runners" do
    offenders = scan(ROOT) { |code| code.match?(/\bRunners?(?:::|\b)|\bRunnerEnvironment\b/) }

    assert_empty offenders, layer_message("The Coder services reference the runners", offenders)
  end

  test "no Coder service schedules work in a hook" do
    offenders = scan(ROOT) { |code| code.match?(/\bafter_commit\b|\bafter_rollback\b|after_all_transactions_commit|\bafter_save\b/) }

    assert_empty offenders, layer_message("A Coder service schedules work in a hook", offenders)
  end

  test "the error classes are defined only in errors.rb" do
    offenders = scan(ROOT) { |code| code.match?(/\bclass\s+(?:#{ERROR_CLASSES.join('|')})\b/) }
                .reject { |line| line.start_with?("#{ROOT}/errors.rb:") }
                .reject { |line| (name = SAME_NAME_ALLOWLIST[line.split(":").first]) && line.include?("class #{name.demodulize} ") }

    assert_empty offenders, layer_message("An error class of Coder::Errors is defined outside errors.rb", offenders)
  end

  test "outside the Coder services only Coder::Interface, Coder::Holder and Coder::Errors are named" do
    offenders = ENTRY_POINT_PATHS.flat_map do |dir|
      Rails.root.glob("#{dir}/**/*.{rb,rake}").flat_map do |file|
        path = relative(file)
        next [] if path.start_with?("#{ROOT}/") || OUTSIDE_ALLOWLIST.key?(path)

        lines(file).filter_map { |number, code| "#{path}:#{number}: #{code.strip}" if code.match?(OUTSIDE_REFERENCE) }
      end
    end

    assert_empty offenders, layer_message("Code outside the Coder services names something other than Interface, Holder and Errors", offenders)
  end

  test "the interface only delegates" do
    offenders = lines(Rails.root.join("#{ROOT}/interface.rb")).filter_map do |number, code|
      "#{ROOT}/interface.rb:#{number}: #{code.strip}" unless code.strip.match?(INTERFACE_LINE)
    end

    assert_empty offenders, layer_message("The interface holds something other than one-line delegations", offenders)
  end

  test "the scan sees what it looks for" do
    assert_match(/\bCore\b/, strip(%(x = Coder::Core::Allocator.new # "Core" in a comment)))
    assert_no_match(/\bCore\b/, strip(%(log("Coder::Core::Allocator") # Core::Allocator)))
    assert_match(OUTSIDE_REFERENCE, strip("x = Coder::Infrastructure::Pool"))
    assert_match(OUTSIDE_REFERENCE, strip("x = ::Coder::Infrastructure::Pool"))
    assert_match(OUTSIDE_REFERENCE, strip("x = Coder::Core::Allocator"))
    assert_no_match(OUTSIDE_REFERENCE, strip("x = ::Coder::Interface; Coder::Holder; Coder::Errors::X"))
    assert_match(INTERFACE_LINE, strip("def delete(integration:, holder:) = Core::Allocator.new(integration: integration, holder: holder).delete"))
    assert_match(INTERFACE_LINE, strip("def exec!(...) = Core::Commands.exec!(...)"))
    assert_no_match(INTERFACE_LINE, strip("def exec!(...) = Core::Commands.exec!(...) if x"))
    assert_no_match(INTERFACE_LINE, strip("def exec!(...) = helper(...)"))
    assert_no_match(OUTSIDE_REFERENCE, strip("x = Activities::Coder::ReapDeadWorkspacesActivity"))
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
    "#{what} (docs/design/agent-runtimes/runner-layers.md §11):\n#{offenders.join("\n")}"
  end
end
