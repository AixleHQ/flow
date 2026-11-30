# frozen_string_literal: true

require "test_helper"

# Only Runners::Infrastructure::Store::Environments fires an event of
# RunnerEnvironmentStateMachine (docs/design/agent-runtimes/runner-layers.md §6.2):
# the core and the adapters change an environment's state through `apply!`. The
# `may_<event>?` predicates are not events and are allowed anywhere.
#
# It is a source scan, so it is a heuristic: it can miss an environment held in a
# variable with another name. Code review is the second guard.
class RunnerEnvironmentOwnershipTest < ActiveSupport::TestCase
  OWNERS = %w[
    app/services/runners/infrastructure/store/environments.rb
    app/state_machines/runner_environment_state_machine.rb
  ].freeze

  EVENTS = %w[finish_build check_in begin_teardown finish_teardown mark_failed unregister].freeze
  # An event called on a record: `environment.check_in!`, `locked.mark_failed!(…)`. The
  # adapter methods of the same names are called on an adapter.
  EVENT_CALL = /\b(?!adapter\b)(?:environment|locked|row|machine|held|target|fresh|bound|env)\.(?:#{EVENTS.join('|')})!?(?![\w?])/

  test "no code outside Store::Environments fires an environment state event" do
    offenders = Rails.root.glob("app/**/*.rb").flat_map do |path|
      relative = path.relative_path_from(Rails.root).to_s
      next [] if OWNERS.include?(relative)

      path.each_line.with_index(1).filter_map do |line, number|
        next if line.lstrip.start_with?("#", "def ")

        "#{relative}:#{number}: #{line.strip}" if line.match?(EVENT_CALL)
      end
    end

    assert_empty offenders, <<~MESSAGE
      Code outside Runners::Infrastructure::Store::Environments fires a RunnerEnvironment state
      event. Change the state through Store::Environments.apply! (runner-layers.md §6.2).
      #{offenders.join("\n")}
    MESSAGE
  end

  test "the scan sees an event called on a record, and not a predicate or an adapter's method" do
    assert_match EVENT_CALL, "locked.mark_failed!(reason)"
    assert_match EVENT_CALL, "environment.check_in! if environment.may_check_in?"
    assert_no_match EVENT_CALL, "locked.may_mark_failed?"
    assert_no_match EVENT_CALL, "adapter.check_in!(locked)"
  end
end
