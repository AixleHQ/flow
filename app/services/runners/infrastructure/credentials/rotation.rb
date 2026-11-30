# frozen_string_literal: true

module Runners
  module Infrastructure
    module Credentials
      # Spends a refresh token on a new pair of the same family
      # (DESIGN.md §9.2). The decision about the environment on a reused token is
      # not here: `rotate_pair!` answers `:reuse_detected` and its caller
      # (Core::Registration.refresh!) fails the environment through its adapter.
      module Rotation
        # How long after a refresh token is spent presenting it again may still be
        # a retry of that refresh, whose response was lost. The runner's retries
        # come about 1, 3, 7, 15 and 31 s after the first failure.
        RETRY_WINDOW = 60.seconds

        REUSE_DETECTED = "credential reuse detected"

        # `outcome` is `:rotated` (with the new `pair`), `:reuse_detected` or
        # `:refused`. `environment` is the credential's environment, locked.
        Result = Data.define(:outcome, :pair, :environment) do
          def rotated? = outcome == :rotated
          def reuse_detected? = outcome == :reuse_detected
        end

        module_function

        # A refresh token presented a second time means two holders have it, so the
        # whole family is revoked. A spent token counts as reused even past its own
        # expiry: the 30-day limit is for a token left unused, and the family it was
        # rotated into may still be live.
        #
        # The one exception is a retry after a lost response (retry?): within
        # RETRY_WINDOW of the spend, while the pair it issued is unused, the pair is
        # revoked and a fresh one issued, as a rotation does. The window counts from
        # the first spend, so a retry does not extend it.
        #
        # Locks in the one order every issuer and revoker uses: the runner (see
        # Store::Locks), then the environment, then the credential, then the pair it
        # issued. So a pair is never issued into a revoked runner or a `gone`
        # environment. It joins the caller's transaction, which commits the
        # revocation and what the caller does with the reuse together.
        def rotate_pair!(credential)
          RunnerCredential.transaction do
            Store::Locks.live_runner_shared!(credential.runner_id)
            environment = RunnerEnvironment.lock.find(credential.runner_environment_id)
            credential.lock!
            if credential.revoked? || environment.out_of_service?
              Result.new(outcome: :refused, pair: nil, environment: environment)
            elsif credential.used?
              issued = RunnerCredential.unrevoked.where(rotated_from_id: credential.id).lock.to_a
              if retry?(credential, issued)
                Revocation.revoke!(issued)
                Rails.logger.info("[Runners::Infrastructure::Credentials::Rotation] refresh retried within the window: " \
                                  "environment #{environment.id}, family #{credential.family_id}")
                rotated(environment, credential)
              else
                Revocation.revoke_family!(credential.family_id)
                Result.new(outcome: :reuse_detected, pair: nil, environment: environment)
              end
            elsif credential.expired?
              Result.new(outcome: :refused, pair: nil, environment: environment)
            else
              credential.update!(used_at: Time.current)
              rotated(environment, credential)
            end
          end
        end

        # A spent refresh token presented again is the runner retrying a refresh
        # whose response it never got when it was spent less than RETRY_WINDOW ago
        # and the pair the spend issued (`issued`, its unrevoked credentials) is
        # whole and unused: the gateway has accepted neither its access token
        # (Tokens.record_use!) nor its refresh token. Anything else is reuse.
        def retry?(credential, issued)
          ok = credential.used_at > RETRY_WINDOW.ago && issued.none?(&:used?)
          ok && issued.map(&:kind).map(&:to_s).sort == %w[access refresh]
        end

        def rotated(environment, credential)
          pair = Tokens.issue_pair!(environment, family_id: credential.family_id, rotated_from: credential)
          Result.new(outcome: :rotated, pair: pair, environment: environment)
        end
        private_class_method :rotated
      end
    end
  end
end
