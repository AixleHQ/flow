# frozen_string_literal: true

module Runners
  module Infrastructure
    module Credentials
      # Ends credentials. Each function is one UPDATE; the caller holds the locks.
      module Revocation
        module_function

        # Every credential of the runner, in the transaction of its own revocation
        # (after the status UPDATE has locked the runner's row). Issuers lock that
        # row first (Store::Locks.live_runner_shared!), so no pair issued
        # concurrently survives.
        def revoke_all!(runner)
          now = Time.current
          runner.credentials.unrevoked.update_all(revoked_at: now, updated_at: now)
        end

        # Every credential of one environment.
        def revoke_environment!(environment)
          now = Time.current
          environment.credentials.unrevoked.update_all(revoked_at: now, updated_at: now)
        end

        def revoke_family!(family_id)
          now = Time.current
          RunnerCredential.unrevoked.where(family_id: family_id).update_all(revoked_at: now, updated_at: now)
        end

        def revoke!(credentials)
          now = Time.current
          RunnerCredential.where(id: credentials.map(&:id)).update_all(revoked_at: now, updated_at: now)
        end
      end
    end
  end
end
