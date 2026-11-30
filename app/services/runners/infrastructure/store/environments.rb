# frozen_string_literal: true

module Runners
  module Infrastructure
    module Store
      # The one owner of an environment's row, its hold and its state events
      # (docs/design/agent-runtimes/runner-layers.md §6.2). An adapter takes the
      # row lock and changes the state through this module, never through the
      # allocator above it; test/state_machines/runner_environment_ownership_test.rb
      # fails when an event of RunnerEnvironmentStateMachine is fired anywhere else.
      #
      # A block given to `locked` does no IO.
      module Environments
        # The events that carry the reason for people.
        REASONED_EVENTS = %i[mark_failed begin_teardown unregister].freeze

        module_function

        # The environment the session holds, or nil.
        def held_by(session)
          RunnerEnvironment.find_by(current_session_id: session.id)
        end

        # The id of the session that holds the environment now, read fresh.
        def holder_id(environment)
          RunnerEnvironment.where(id: environment.id).pick(:current_session_id)
        end

        # The row, locked and re-read, and with a `holder` only while that
        # session holds it. Yields it and answers the block's value, or nil when
        # the row is gone or the session no longer holds it. Joins a transaction
        # that is open.
        def locked(environment, holder: nil)
          RunnerEnvironment.transaction do
            scope = RunnerEnvironment.where(id: environment.id)
            scope = scope.where(current_session_id: holder.id) if holder
            row = scope.lock.first
            yield row if row
          end
        end

        # The runner's lock first (the one that accepts a retired runner), then the
        # row's: what ending a registration takes, in the order of every issuer and
        # revoker (Locks).
        def locked_under_runner(environment, &)
          RunnerEnvironment.transaction do
            Locks.runner_shared!(environment.runner_id)
            locked(environment, &)
          end
        end

        # Fires the events of RunnerEnvironmentStateMachine in the order given,
        # under the row's lock, in one transaction: an order of several events never
        # half-applies. An event the state does not allow raises
        # Errors::InvalidTransition and rolls it back. A caller that tolerates a
        # repeat checks `may_<event>?` first, inside `locked`, so the check and the
        # event are under one lock. Saves the row and answers it, or nil when the
        # row is gone or the `holder` lost it.
        def apply!(environment, *events, reason: nil, holder: nil)
          locked(environment, holder: holder) do |row|
            events.each do |event|
              unless row.public_send(:"may_#{event}?")
                raise Errors::InvalidTransition,
                      "environment #{row.id} cannot #{event.to_s.humanize(capitalize: false)}: it is #{row.state}"
              end

              if reason && REASONED_EVENTS.include?(event)
                row.public_send(:"#{event}!", reason)
              else
                row.public_send(:"#{event}!")
              end
            end
            row
          end
        end

        # An idle, heard environment of the runner, lowest id first, taken
        # `FOR UPDATE SKIP LOCKED` and held by the session; nil when none is free.
        def take_free!(runner, session)
          environment = RunnerEnvironment.free.heard.where(runner_id: runner.id).order(:id)
                                         .lock("FOR UPDATE SKIP LOCKED").first
          environment&.update!(current_session_id: session.id)
          environment
        end

        # The only insert of a row. Held by `holder` (a session) when it is given.
        def create!(runner:, attributes:, holder: nil)
          RunnerEnvironment.create!(attributes.merge(runner: runner, company_id: runner.company_id, current_session_id: holder&.id))
        end

        # The hold goes and nothing else: the environment is in service again.
        # Under the environment's row lock, and only while `session` holds it and
        # the environment is in service.
        def free!(environment, session)
          RunnerEnvironment.transaction do
            held = RunnerEnvironment.where(id: environment.id, current_session_id: session.id,
                                           state: RunnerEnvironment::IN_SERVICE_STATES).lock.first
            held&.update!(current_session_id: nil, state_reason: nil)
          end
        end

        # The environment the session holds stops holding it, for a session whose
        # runner is revoked or deleted, whose environment nothing will ever answer.
        # Under the row's lock, and only while the session holds it. An environment
        # holds at most one session (`current_session_id` is unique), so there is one
        # row. Answers the id of the environment that was let go, or nil: its caller
        # tells the relay.
        def let_go!(session)
          RunnerEnvironment.transaction do
            held = RunnerEnvironment.where(runner_id: session.runner_id, current_session_id: session.id).lock.first
            next nil unless held

            held.update!(current_session_id: nil)
            held.id
          end
        end
      end
    end
  end
end
