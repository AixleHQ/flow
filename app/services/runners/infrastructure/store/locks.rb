# frozen_string_literal: true

module Runners
  module Infrastructure
    module Store
      # The runner row's locks, and the one lock order of every issuer and
      # revoker: the runner, then the environment, then its credentials
      # (runner-layers.md §6.1). This is the only code that locks a runner row.
      module Locks
        module_function

        # `FOR UPDATE`: the serial count of `Core::Allocation.acquire!`. A runner
        # Revoke either waits for the acquisition and finds the hold it made, or
        # commits first and the acquisition refuses a retired runner.
        def runner_for_update!(runner_id)
          Runner.lock("FOR UPDATE").find(runner_id)
        end

        # Holds the runner's row against a revocation until the caller's
        # transaction ends, and refuses a runner that is already revoked or
        # deleted. Revoking updates that row before it revokes the runner's
        # credentials in the same transaction, so an issuer that takes this lock
        # first has its pair revoked with the rest, and one that takes it after
        # sees the runner revoked (DESIGN.md §9.3). `FOR SHARE` lets issuers of one
        # runner run side by side; only the revocation waits.
        def live_runner_shared!(runner_id)
          runner = runner_shared!(runner_id)
          raise Credentials::Refused.new("runner_revoked", "The runner is revoked or deleted.") if runner.retired?

          runner
        end

        # The same lock for a retired runner too: what ending an environment's
        # registration takes, which runs after its runner was revoked or deleted
        # (runner-coder.md §6.1).
        def runner_shared!(runner_id)
          Runner.lock("FOR SHARE").find(runner_id)
        end
      end
    end
  end
end
