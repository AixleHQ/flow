# frozen_string_literal: true

require "test_helper"

# Only Runners::Core::Registration fires the `revoke` event of a Runner
# (docs/design/agent-runtimes/runner-layers.md §9.2): a runner's Revoke and Delete are
# `revoke_runner!` and `delete_runner!`, which also end its credentials, its sessions
# and its environments. A console or a model callback that fired the event would retire
# the runner and leave the rest running.
#
# It is a source scan, so it is a heuristic. Code review is the second guard.
class RunnerOwnershipTest < ActiveSupport::TestCase
  OWNERS = %w[
    app/services/runners/core/registration.rb
    app/state_machines/runner_state_machine.rb
  ].freeze

  REVOKE_CALL = /\brunner\w*\.revoke!?(?![\w?])|public_send\(:"?revoke!?"?\)|transition\(:revoke\b/

  test "no code outside Core::Registration fires a runner's revoke" do
    offenders = Rails.root.glob("app/**/*.rb").flat_map do |path|
      relative = path.relative_path_from(Rails.root).to_s
      next [] if OWNERS.include?(relative)

      path.each_line.with_index(1).filter_map do |line, number|
        next if line.lstrip.start_with?("#", "def ")

        "#{relative}:#{number}: #{line.strip}" if line.match?(REVOKE_CALL)
      end
    end

    assert_empty offenders, <<~MESSAGE
      Code outside Runners::Core::Registration fires a Runner's revoke. Call
      Core::Registration.revoke_runner! or .delete_runner! (runner-layers.md §9.2).
      #{offenders.join("\n")}
    MESSAGE
  end

  test "the scan sees a revoke, and not its predicate" do
    assert_match REVOKE_CALL, "runner.revoke!"
    assert_no_match REVOKE_CALL, "runner.may_revoke?"
  end
end
