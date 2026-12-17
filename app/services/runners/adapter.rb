# frozen_string_literal: true

module Runners
  # The interface of the third layer (docs/design/agent-runtimes/runner-layers.md §5):
  # what is specific to one runner type. `Adapter.for(runner)` is the registry. One
  # class per type under `adapters/<type>`; a type without an adapter cannot be
  # created: kubernetes arrives with phase 6.
  #
  # Adapters call only downward: the infrastructure (Infrastructure::*), the models
  # and other domain services outside Runners. They never call a core module
  # (Core::*) and never take the runtime as an argument. Every method is declared here
  # and raises NotImplementedError: each type implements each method, and a type that
  # cannot do something answers so (`Manual#new_environment` is nil); only an action
  # with no meaning for the type raises Errors::UnsupportedOperation. Whether a method
  # runs inside or outside a transaction, and what IO it does, is §7.2 of the design.
  class Adapter
    class UnavailableType < StandardError; end

    # What a type's health check finds (DESIGN.md §2.5): one of Runner's health
    # statuses, `pending` for a runner whose first machine has not registered yet, and
    # the reason for people. Core::Management.check_health! applies it.
    Health = Data.define(:status, :reason)

    # A refusal to launch a session on a runner: the reason is one of
    # Reasons::LAUNCH_REFUSALS, the message is for people (DESIGN.md §10).
    Refusal = Data.define(:reason, :message)

    # What the entry point owns and an adapter's `release!` needs, as values and
    # callables, never the runtime itself (runner-layers.md §5.4): how the session
    # ended (`failed`), the image `env.scrub` runs from, a callable that answers the
    # deadline of one op (each op has its own budget, capped by the activity's end),
    # and the callable that runs between two looks at an op (heartbeat and cancellation).
    ReleaseContext = Data.define(:failed, :scrub_image, :deadline_at, :on_wait)

    # The methods the base class implements for every type, so a type need not.
    SHARED_METHODS = %i[finish_leaving! let_go! retire_idle_environments! retire_unheard! keep_alive!].freeze

    REGISTRY = { "manual" => "Runners::Adapters::Manual", "coder" => "Runners::Adapters::Coder" }.freeze

    class << self
      def for(runner) = for_type(runner.runner_type)

      def for_type(type)
        name = REGISTRY[type.to_s]
        raise UnavailableType, "#{type.presence || 'This'} runners are not available yet" if name.nil?

        name.constantize.new
      end

      def available_types = REGISTRY.keys

      def available?(type) = REGISTRY.key?(type.to_s)

      def type = raise(NotImplementedError)
      def config_schema = Infrastructure::ConfigSchema.for_type(type)
    end

    def type = self.class.type
    def config_schema = self.class.config_schema

    # -- What the type is, and how it is doing ----------------------------------

    # `Capabilities` (provisionable, rebuildable). The config rules are not here:
    # they are data and pure functions in Infrastructure::ConfigSchema, which `Runner`'s
    # validation calls.
    def capabilities(_runner) = raise(NotImplementedError)

    # The runner's health from what the platform already knows, with no outbound
    # call for a `manual` runner (DESIGN.md §2.5, §5). Returns a Health.
    def check_health(_runner, now: Time.current) = raise(NotImplementedError)

    # What the platform knows of an environment's session container without asking
    # the machine (DESIGN.md §5.1): `:running` while the machine is heard, `:unknown`
    # when it is not, and `:missing` for a type that can tell a removed machine from
    # one that is off.
    def observe(_environment, now: Time.current) = raise(NotImplementedError)

    # Why a session cannot be launched on the runner now: nil, or a Refusal
    # (`runner_unreachable` and the message that names what is wrong). `pick_from`
    # says where another runner is picked, for the message.
    def launch_refusal(_runner, pick_from: nil) = raise(NotImplementedError)

    # The environments the runner page lists, as a relation.
    def listed_environments(_runner) = raise(NotImplementedError)

    # `{ busy:, total: }` of the runner's environments, or nil.
    def machine_counts(_runner) = raise(NotImplementedError)

    # -- Registration -------------------------------------------------------------

    # The single-use token an operator installs a machine with. A type whose
    # environments the platform makes raises Credentials::Refused ("runner_not_manual").
    # In a transaction, under the runner's shared lock.
    def issue_registration!(_runner, created_by: nil) = raise(NotImplementedError)

    # The row the registration token is bound to, locked and checked (it is the
    # runner's, and in a state that may be filled); nil for a type whose machines
    # register themselves. Raises Credentials::Refused("invalid_token"). Second in
    # the lock order (runner, environment, credentials).
    def lock_registration_target!(_credential) = raise(NotImplementedError)

    # The environment a machine registers as: a new row (`manual`) or the locked
    # `target` filled (a provisioned type). Raises Credentials::Refused("invalid_registration").
    def register_machine!(_credential, _target, _attributes) = raise(NotImplementedError)

    # The machine reported in and its preflight passed. `manual`: nothing (a
    # registered machine is in service). Provisioned: `booting` to `idle`.
    def check_in!(_environment) = raise(NotImplementedError)

    # An environment's registration ends (a Revoke of it, its own `unregister`, or
    # its runner revoked or deleted): its credentials are revoked, a live session
    # fails with the message that names the machine, and the row leaves service
    # (§6.1). State only: the IO of leaving is #teardown!. Answers whether the row
    # held a session. `ended_by` is how the message says it left.
    def end_registration!(_environment, ended_by:) = raise(NotImplementedError)

    # -- The start path ------------------------------------------------------------

    # The attributes of a new environment row, when this type can make one for a
    # session that finds none free (`state`, `origin`, `key`, and what else the row
    # needs), or nil when it cannot: the core then asks #wait_for_environment!.
    def new_environment(_runner) = raise(NotImplementedError)

    # When none is free and none can be made: raises ContainerRuntime::CapacityError
    # so the session waits, or Errors::NoEnvironment when the runner has nothing
    # that can take a session.
    def wait_for_environment!(_runner, _session) = raise(NotImplementedError)

    # One step toward the environment being ready for the session that holds it:
    # `:ready` or `:pending`, or raises Errors::ProvisionError (the environment
    # failed) or ContainerRuntime::CapacityError (the wait goes on). Called outside
    # the runner's lock and outside a transaction.
    def advance!(_environment, now: Time.current) = raise(NotImplementedError)

    # Whether the session's cleanup waits for an environment that is not heard,
    # because it will be heard again, rather than going on without it.
    def cleanup_waits_for_unheard?(_environment) = raise(NotImplementedError)

    # The session that held the environment is done with it (after its container
    # was stopped): clean it and give it back, or begin deleting it. Does not count
    # the session's outcome: `context.failed` says how the session ended, which is for
    # the cleanup level only. Outside a transaction.
    def release!(_environment, _session, _context) = raise(NotImplementedError)

    # The environment itself failed (its reset, its check-in, its credentials): take
    # it out of rotation with the reason for people. With a `holder`, only while that
    # session still holds it. State only.
    def fail!(_environment, _reason, holder: nil) = raise(NotImplementedError)

    # The IO of leaving service, run by the core method that changed the state, after
    # its transaction. `manual`: nothing. Idempotent.
    def teardown!(_environment) = raise(NotImplementedError)

    # Replace a failed environment. Raises Errors::UnsupportedOperation for a type
    # that cannot.
    def rebuild!(_environment) = raise(NotImplementedError)

    # An environment held by a session whose cleanup will never run (its workflow
    # ended without one), settled by Core::Allocation.sweep_abandoned! under no lock
    # of ours: answers `:released`, `:failed`, `:reset_sent` or `:untouched`. Never
    # waits for an operation.
    def settle_abandoned!(_environment_id) = raise(NotImplementedError)

    # -- What follows a change of state (the same for every type) -----------------

    # What follows a state change that may have taken the environment out of service,
    # run by the core method that made it, after its transaction: the teardown of an
    # environment that is `tearing_down` (its IO, idempotent), then the relay is told
    # if the hold changed from `held_before` (the id of the session that held it
    # before the change, or nil). The one place this sequence is written.
    def finish_leaving!(environment, held_before)
      teardown!(environment) if RunnerEnvironment.tearing_down.exists?(environment.id)
      Infrastructure::Relay::Signals.hold_changed(environment.id, held_before)
    end

    # A changed reuse policy retires the runner's idle environments that no session holds,
    # called inside the transaction that saves the runner. A type whose idle environments
    # are not the platform's to retire (`manual`: the customer's own machines) does
    # nothing. State only.
    def retire_idle_environments!(_runner) = nil

    # An idle environment that nobody hears is retired (the reconciler's rule). A type
    # that keeps no idle environment of its own does nothing. Answers whether it was.
    def retire_unheard!(_environment, now: Time.current) = false

    # Keeps the machine of an environment a session holds from being stopped while it
    # works (runner-coder.md §19). A type whose machines Aixle does not stop does nothing
    # and answers nil.
    def keep_alive!(_environment, now: Time.current) = nil

    # The session stops holding its environment, if it holds one, and the relay is told:
    # for a session that failed while its environment is away for good (a runner that
    # was revoked or deleted). Answers whether it held one.
    def let_go!(session)
      environment_id = Infrastructure::Store::Environments.let_go!(session)
      Infrastructure::Relay::Signals.machine_session(environment_id, nil) if environment_id
      environment_id.present?
    end

    private

    # A live session of an environment whose registration ended fails with a message
    # that names the machine (docs/design/agent-runtimes/DESIGN.md §9.3). A
    # compare-and-set: a session that finished or was cancelled meanwhile keeps its
    # outcome. Run after the environment's own transaction.
    def end_session(environment, session_id, ended_by)
      session = TerminalSession.find_by(id: session_id)
      return if session.nil?

      Sessions::Lifecycle.fail_if(
        session,
        error_message: "Machine \"#{environment.label}\" of runner \"#{environment.runner.name}\" was #{ended_by}."
      )
    end
  end
end
