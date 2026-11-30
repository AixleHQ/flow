# frozen_string_literal: true

module Runners
  module Infrastructure
    module Store
      # The guard of docs/design/agent-runtimes/runner-layers.md §7.1 rule 3: a
      # method that does IO (an op sent to a machine, a wait, a call to the
      # type's API, a publish) refuses to run inside a transaction, so a lock is
      # never held across it.
      module Transactions
        module_function

        # Raises Errors::InTransaction when a transaction is open. The test
        # suite's own wrapping transaction is not joinable, so tests do not trip it.
        def none_open!(what)
          return unless ActiveRecord::Base.connection.current_transaction.joinable?

          raise Errors::InTransaction, "#{what} does IO and must not run inside a transaction"
        end
      end
    end
  end
end
