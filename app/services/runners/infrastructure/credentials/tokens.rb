# frozen_string_literal: true

module Runners
  module Infrastructure
    module Credentials
      # Mints, issues and checks the tokens of the runner gateway
      # (docs/design/agent-runtimes/DESIGN.md §9.2). A token is returned once, by the
      # call that issues it; only its SHA-256 digest is stored (RunnerCredential).
      #
      #   token = Tokens.mint_unbound_registration!(runner)    # "Add machine" (an adapter's issue_registration!)
      #   token = Tokens.mint_bound_registration!(environment) # the platform's own install (an adapter's inject_bootstrap)
      #   pair  = Tokens.issue_pair!(environment)              # on register
      #
      # Each minting function has one behaviour and checks no runner type: only an
      # adapter calls them (runner-layers.md §5.3).
      module Tokens
        REGISTRATION_TTL = 1.hour
        ACCESS_TTL = 1.hour
        # A refresh token is used once, so this is also how long one may go unused.
        REFRESH_TTL = 30.days

        PREFIXES = { registration: "arreg_", access: "aracc_", refresh: "arref_" }.freeze

        # The access token is what the runner sends on every call; the refresh
        # token is sent only to POST /runner/v1/token.
        Pair = Data.define(:access_token, :access_token_expires_at, :refresh_token, :refresh_token_expires_at)

        module_function

        # A single-use token that registers one machine within an hour, bound to
        # nothing: whichever machine spends it creates its environment. Like every
        # issuer, it locks the runner first, so a revoked or deleted runner gets no
        # token and a revocation running alongside revokes the one minted here.
        # `created_by` is the user who asked for it; the machine that spends the token
        # is recorded as added by them.
        def mint_unbound_registration!(runner, created_by: nil)
          token = generate(:registration)
          RunnerCredential.transaction do
            live = Store::Locks.live_runner_shared!(runner.id)
            RunnerCredential.create!(runner: live, kind: :registration, token_digest: RunnerCredential.digest(token),
                                     expires_at: REGISTRATION_TTL.from_now, created_by: created_by)
          end
          token
        end

        # The environment's own single-use registration token (runner-coder.md §8.1):
        # it fills that row when it is spent. The environment is `provisioning` and
        # has no registration credential yet. One token is minted per environment,
        # once: the plaintext cannot be recovered, so a second one would mean a
        # second install. The runner is locked first, then the row.
        def mint_bound_registration!(environment)
          token = generate(:registration)
          RunnerCredential.transaction do
            live = Store::Locks.live_runner_shared!(environment.runner_id)
            bound = RunnerEnvironment.where(id: environment.id, runner_id: live.id).lock.first
            unless bound&.provisioning?
              raise ArgumentError, "a registration token is bound to an environment of the runner, in provisioning"
            end
            raise ArgumentError, "a registration token was already minted for this environment" if bound.credentials.where(kind: "registration").exists?

            RunnerCredential.create!(runner: live, kind: :registration, token_digest: RunnerCredential.digest(token),
                                     expires_at: REGISTRATION_TTL.from_now, runner_environment: bound)
          end
          token
        end

        def issue_pair!(environment, family_id: SecureRandom.uuid, rotated_from: nil)
          access = generate(:access)
          refresh = generate(:refresh)
          now = Time.current
          common = { runner_id: environment.runner_id, company_id: environment.company_id,
                     runner_environment_id: environment.id, family_id: family_id, rotated_from_id: rotated_from&.id }
          RunnerCredential.create!(common.merge(kind: :access, token_digest: RunnerCredential.digest(access),
                                                expires_at: now + ACCESS_TTL))
          RunnerCredential.create!(common.merge(kind: :refresh, token_digest: RunnerCredential.digest(refresh),
                                                expires_at: now + REFRESH_TTL))
          Pair.new(access_token: access, access_token_expires_at: now + ACCESS_TTL,
                   refresh_token: refresh, refresh_token_expires_at: now + REFRESH_TTL)
        end

        # The credential `token` names if it may be used now: not revoked, not
        # expired, not of a `gone` or `failed` environment (§9.2) and, for a
        # single-use registration token, not used.
        def usable(token, kind:)
          credential = RunnerCredential.find_by_token(token, kind: kind)
          return nil if credential.nil? || credential.revoked? || credential.expired?
          return nil if credential.registration? && credential.used?
          return nil if credential.runner_environment&.out_of_service?

          credential
        end

        # The refresh credential `token` names if it may be presented to rotate:
        # not revoked, not of a `gone` or `failed` environment, and either unexpired
        # or spent. A spent one passes, even past its own expiry, so that the
        # rotation can detect its reuse (§9.2). Anything else is refused before the
        # runner or the flag is checked (§6.2).
        def refreshable(token)
          credential = RunnerCredential.find_by_token(token, kind: :refresh)
          return nil if credential.nil? || credential.revoked?
          return nil if credential.expired? && !credential.used?
          return nil if credential.runner_environment&.out_of_service?

          credential
        end

        # Records an access token's first accepted use, which ends the retry
        # window of the refresh that issued it (Rotation.retry?). One write per
        # token: a token already marked is not written again.
        #
        # Returns false when the token was revoked before its use was recorded,
        # and the request must then be refused. The update sets `used_at` only on
        # an unrevoked row and takes that row's lock, which the rotation also takes
        # when it reads the issued pair, so the two are serialized: if a retry
        # revokes the pair first, the update changes no row; if the use commits
        # first, the rotation sees it and treats the spent token as reuse. A row that
        # a concurrent request of the same token marked first is still accepted.
        def record_use!(credential)
          return true if credential.used?

          now = Time.current
          recorded = RunnerCredential.where(id: credential.id, used_at: nil, revoked_at: nil)
                                     .update_all(used_at: now, updated_at: now) == 1
          return RunnerCredential.unrevoked.where(id: credential.id).where.not(used_at: nil).exists? unless recorded

          credential.used_at = now
          true
        end

        def generate(kind)
          "#{PREFIXES.fetch(kind)}#{SecureRandom.urlsafe_base64(32)}"
        end
      end
    end
  end
end
