# frozen_string_literal: true

module Runners
  module Infrastructure
    module Operations
      # One op sent to the environment's machine and awaited: the enqueue, the wake
      # of the machine's poll, the wait for the result, and an Outcome
      # (runner-layers.md §5.4, §7.1). It does IO, so it refuses to run inside a
      # transaction. A session that no longer holds the environment has nobody to
      # ask: the op answers as a container that is not there, and nothing is enqueued.
      module Run
        module_function

        # `deadline_at` bounds the wait. `on_wait` runs between two looks at the
        # op: the activity's heartbeat and cancellation.
        def call(environment, session, op:, payload:, deadline_at:, on_wait: nil)
          Store::Transactions.none_open!("Operations::Run.call")
          operation = Queue.enqueue!(environment, op: op, payload: payload, deadline_at: deadline_at, session: session)
          return Outcome.no_session_container(op) if operation.nil?

          Queue.wake(operation)
          operation = Queue.await(operation, on_wait: on_wait)
          Outcome.new(op: op, state: operation.state.to_s, result: operation.result)
        end
      end
    end
  end
end
