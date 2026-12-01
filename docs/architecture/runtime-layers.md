# Runtime and Runner Adapter Layers

How a session start travels from the phase activity down to the machine it runs on, what each layer decides, and what every runtime and runner type guarantees whichever one the session uses. A new runtime or runner type has to keep these guarantees.

This describes the code as it is. The runner services are laid out in the layers of `docs/design/agent-runtimes/runner-layers.md`: the core, the adapters (`manual`, and `Adapters::Provisioned`, the base of the types whose environments the platform makes, with `Adapters::Coder`) and the infrastructure. The `coder` type (`docs/design/agent-runtimes/runner-coder.md`) is registered and runs sessions, but is not offered or creatable from the UI yet (`Adapter::UNRELEASED_TYPES`). Class and method names are the reference; each statement can be checked in the file named next to it.

## The layers

```
ContainerWorkflowV2
  → AdmittedPhaseActivity            (app/temporal/activities/container/admitted_phase_activity.rb)
    → ContainerService               (app/services/container_service.rb)
      → the strategy                 (app/services/container_strategies/)
        → ContainerRuntime           (app/services/container_runtime/)
            DockerRuntime | KubernetesRuntime | RunnerRuntime
          → for a runner only, four layers (app/services/runners/):
            L1 entry points    RunnerRuntime, the gateway and runner controllers, the Temporal activities
            L2 core            Runners::Core::Allocation | Registration | Selection | Management   (core/)
            L3 adapters        Runners::Adapter.for(runner) → Adapters::Manual | a subclass of Adapters::Provisioned   (adapters/)
            L4 infrastructure  Runners::Infrastructure::Store | Credentials | Operations | Gateway | Relay | ConfigSchema   (infrastructure/)
```

A layer calls the layers below it and nothing above (`runner-layers.md` §3). An adapter calls only the infrastructure, the models and domain services outside `Runners` (`Sessions::Lifecycle.fail_if`); it never calls a core module and never takes the runtime as an argument: what it needs from the entry point arrives as values and callables (`Adapter::ReleaseContext`). The infrastructure references neither the core nor an adapter. A core module does not call another core module; what two share is in the infrastructure (`Store::RunnerStatus.check!`). `test/services/runners/layering_test.rb` checks these rules by reading the source.

| Layer | Decides | Leaves to others |
|-------|---------|------------------|
| `ContainerWorkflowV2` | The phase order (`pull_image`, `create_container`, `start_container`, `exec`), that `cleanup` always runs after them, and how long to wait: 30 s between capacity retries (`CAPACITY_RETRY_INTERVAL`), 15 s between cleanup retries (`CLEANUP_RETRY_INTERVAL`). | What a phase does. |
| `AdmittedPhaseActivity` | Whether a phase may run at all (`SessionAdmissionService.permit!`, `SessionService.revalidate_admission!`), the session's move to `running` (`Sessions::Lifecycle.start`), the durable operation record before a runtime call (`begin_operation!`), the runtime's identity before the create, and what a failure means: `CapacityError` becomes `capacity_wait`, anything else is raised non-retryable. In `cleanup`, whether the reservation can be released. | Which runtime serves the session (`ContainerRuntime.for_session`), and everything a phase does inside the container. |
| `ContainerService` | Only the hook order of one phase: `before_X`, `X`, `after_X`. It merges each hook's returned hash into the phase state, removes `CREATE_ONLY_KEYS` (the environment with the session's secrets) from the result, and wraps any error in `PhaseError`. | Timeouts and signals (Temporal's), retries, and what the hooks do. |
| The strategy (`BaseStrategy` and subclasses) | What to run: the image, the container spec (name, labels, environment, command), and the order of runtime calls inside a phase. It reaches the runtime only through `runtime`, which is `ContainerRuntime.for_session`. | Where the container runs, and how a call is carried out. |
| `ContainerRuntime` (`BaseRuntime` interface) | How and where: create, start and wait for ready, `exec`, file I/O, status, callback addresses, and for a session its `session_identity`, `session_absent?`, `cleanup_ready?`, `cleanup_session` and `transient_error?`. `RunnerRuntime` turns each call into one op (`Infrastructure::Operations::Run`) and calls `Core::Allocation` for the session's environment: `acquire!`, `cleanup_ready?`, `stop_first?`, `release!`. | Whether to start, wait or give up (the activity), and what the container runs (the strategy). |
| L1: the runner entry points | Turn a request, an activity input or a session into named parameters, and map a named error to a status or a Temporal error. They call one module, `Runners::Interface`, and nothing behind it (see below): the gateway controllers call `register!`, `check_in!`, `refresh!` and `unregister!`; the runner pages call `issue_token!`, `revoke!`, `revoke_runner!`, `delete_runner!` and the management methods; `SessionService` and `WorkflowService` call the selection methods; the activities call `sweep_abandoned!`, `scan_contact!`, `finish_pending_retirements!` and `check_health!`. | Anything about an environment's state, a hold, a credential or a runner's status. |
| L2: `Runners::Core::*` | What is the same for every type: the transaction, the order of locks, the retired-runner refusal, the `max_environments` count (`tearing_down` and `failed` rows count until `gone`), the idempotence of a retried acquire, the capacity wait, the grace of contact loss, the refusals of a registration, and the order "transaction, then IO step, then signals". It calls `Adapter.for(runner)` and then the adapter's method. | The runner's type: it never reads `runner_type`, `origin`, a capability or a policy. It does not count a session's outcome, and keeps no failure count. |
| L3: `Runners::Adapters::*` | What the type does: how an environment comes into being, how it is made ready, what happens to it after a session, when it fails, how it ends, how its health is read (`runner-layers.md` §5.2). | A lock order, a hold, a count, a session's state, a transaction around several environments. |
| L4: `Runners::Infrastructure::*` | Mechanism with no type: `Store::Environments` is the only code that fires `RunnerEnvironmentStateMachine` events (`apply!`) and inserts or frees a row; `Store::Locks` is the only code that locks a runner row; `Credentials` mints, issues, rotates and revokes; `Operations` queues and awaits ops; `Gateway` and `Relay` serve the protocol and the relay. | Which type is calling. |

On the admitted path the activity's `cleanup` does not call the strategy's `cleanup`. It calls the strategy's `before_cleanup` (output collection), then `runtime.cleanup_session`.

## The one public module

Code outside `app/services/runners` calls `Runners::Interface` and nothing behind it: not `Core`, `Adapters` or `Infrastructure`. Each method of the module delegates to one method of a core module, or to read-only infrastructure (`Interface.valid_protocol?`, `.min_version`, `.valid_checks`, `.record_operation_result!`), with the same arguments and answer. It holds no logic. The name says what it is: the interface a caller programs against; `Gateway` was taken by `Infrastructure::Gateway` and the runner gateway, and `Api` reads as HTTP.

A caller may also reference `Runners::Errors`, `Runners::Reasons`, and the four entries of `OUTSIDE_ALLOWLIST` in `test/services/runners/layering_test.rb`, each with its reason there: `Runners::Adapter::ReleaseContext` (the values the runtime hands a release), `Credentials::Refused` and `ResultUploads::Unreadable` (errors that a caller maps), and `ConfigSchema` (the pure checks `Runner`'s validations call). `layering_test.rb` fails on any other `Runners::` constant outside the directory, and on an interface method that is more than one delegation. A method a caller needs and the interface lacks is added to the interface.

What follows a state change is written once, on the adapter base: `Adapter#finish_leaving!(environment, held_before)` (the teardown of an environment that is `tearing_down`, then the relay's signal if the hold changed) and `Adapter#let_go!(session)` (the session stops holding its environment, then the relay is told). Every core method that changes a state calls them.

## Where differences between types live

A difference between types lives in the implementation of one layer, behind one method with one implementation per type. Callers call the method and do not check the type.

- **Runtime.** `ContainerRuntime.for_session(session)` is the one place that picks the runtime: `RunnerRuntime` when the session has a `runner_id`, otherwise `ContainerRuntime.build` (Docker or Kubernetes from `Settings.container_runtime`). Everything after it calls the `BaseRuntime` methods. The same methods give each runtime's own answer: `session_identity` (`terminal-<route token>` on Docker, `<namespace>/terminal-<route token>` on Kubernetes, `runner-session-<id>` on a runner), `session_absent?`, `cleanup_session`, `callback_url` (the `Settings` value on the hosted runtimes, the session's callback proxy on a runner), `transient_error?` (Kubernetes only; the default is false), `cleanup_ready?` (the default is true; `RunnerRuntime` waits while an earlier op is open on the machine).
- **Runner adapter.** `Runners::Adapter.for(runner)` picks the adapter from `REGISTRY` by `runner_type`; a type without one raises `UnavailableType`. `Adapter::UNRELEASED_TYPES` (`coder`) names the types that have an adapter and that nobody can create yet: `Adapter.available_types` leaves them out, and `Core::Management.save` refuses to create one. `Runners::Adapter` declares every method and raises `NotImplementedError`, so no default hides a type that forgot one: `capabilities`, `check_health`, `observe`, `launch_refusal`, `listed_environments`, `machine_counts`; for a registration `issue_registration!`, `lock_registration_target!`, `register_machine!`, `check_in!`, `end_registration!`; for a session `new_environment`, `wait_for_environment!`, `advance!`, `cleanup_waits_for_unheard?`, `release!`, `fail!`, `teardown!`, `rebuild!`, `settle_abandoned!`. `Adapters::Manual` answers each as `manual` behaves: `observe` is `:running` while the machine is heard and `:unknown` after, and never `:missing`; `issue_registration!` mints a token bound to nothing and `register_machine!` creates the row; `check_in!` does nothing; `new_environment` is `nil` (an operator installs the machines); `advance!` is `:ready`; `release!` is the scrub or the reset by the runner's policy; `fail!` takes the machine out of rotation; `end_registration!` makes it `gone`; `teardown!` does nothing; `cleanup_waits_for_unheard?` is `true`; `rebuild!` raises `Errors::UnsupportedOperation`. Its launch availability and messages are `Adapters::Manual::Availability`.
- **The environment's states.** `RunnerEnvironmentStateMachine` has two arms, and the states of the two never mix: a `manual` machine is `registered` (and `failed`, `gone`), and an environment the platform creates goes `provisioning`, `booting`, `idle`, then `tearing_down` and `gone`; `failed` leads to `tearing_down` there. `RunnerEnvironment#in_service?` (`registered` or `idle`) is the one definition of "can take a session", read by the `free` scope and the core. Only `Infrastructure::Store::Environments.apply!` fires the events; it raises `Errors::InvalidTransition` for an event the state does not allow, and a caller that tolerates a repeat checks `may_<event>?` inside `Store::Environments.locked` (`test/state_machines/runner_environment_ownership_test.rb`).
- **Making an environment ready.** A type whose environments the platform makes subclasses `Adapters::Provisioned`, whose `advance!` is the step machine (one step per call, each idempotent, the clock of `Settings.runners.bootstrap_timeout` starting with the first `external_id`), and supplies `provision`, `prepare`, `inject_bootstrap` and `teardown!`. Its `release!`, `fail!`, `end_registration!` and `rebuild!` begin the teardown and change state only; the core method that called them runs `teardown!` after its transaction.
- **A runner's own columns.** Which `reuse_policy` values a type takes, its default, and whether `max_environments` and an `integration` are there are data of the type (`Infrastructure::ConfigSchema.record_rules`), which `Runner`'s validation reads.
- **`exec` and `exec!`.** Each runtime implements both; callers pick between them by what they need to know, not by runtime (see guarantee 6).

## Transactions and IO

The rules of `runner-layers.md` §7, for every type:

- An **in-tx** method (the adapter's `fail!`, `end_registration!`, `check_in!`, `register_machine!`, `issue_registration!`, `wait_for_environment!` and its reads) does database work only and may run inside its caller's transaction. An **outside** method (`advance!` of a provisioned type, `release!`, `settle_abandoned!`, `teardown!`, and every core method that does IO) is called with no transaction open, opens a short one for each state change, and refuses to run inside one (`Infrastructure::Store::Transactions.none_open!` raises `Errors::InTransaction`).
- The method that ran the transaction runs the IO step as its next statements: the adapter's `teardown!`, then the relay's signals (`Infrastructure::Relay::Signals`, published at once, best effort). An enqueue only inserts the op; its caller wakes the machine's poll (`Operations::Queue.wake`; `Operations::Run.call` does both). No runner code schedules work with `after_commit`, an `after_save` that does IO, or `ActiveRecord.after_all_transactions_commit`; the one exception is `Sessions::Lifecycle`, which publishes `session_ended` after a session's change commits. A missed signal is covered by the relay's reconcile pass, and a missed wake by the runner's next long-poll.
- A runner's Revoke or Delete is two steps (`Core::Registration.revoke_runner!`, `.delete_runner!`): the transaction that retires the runner and revokes its credentials, then each session and environment ended in its own. `Core::Registration.finish_pending_retirements!`, on the schedule of the abandoned-session sweep, ends what a crash between the two steps left.

## What every runtime and runner type guarantees

Each guarantee names the code that holds it and a test that covers it where one exists.

### 1. A start that cannot succeed fails through one path

A session whose container or machine cannot start fails the same way on every runtime:

1. The runtime raises from `create_container`, or from the wait for readiness (`wait_for_ready`, called in the `start_container` phase). A runner with no machine that can take a session raises `Runners::Errors::NoEnvironment`; an environment that could not be made ready raises `Runners::Errors::ProvisionError`, which `RunnerRuntime#create_container` turns into a `CreateRefusedError`; a refused or failed `container.start` raises `CreateRefusedError` or `RuntimeError`.
2. `ContainerService#run_phase` wraps it in `PhaseError`.
3. `AdmittedPhaseActivity#run` raises it with `TemporalExceptions.non_retryable`, so Temporal does not retry the activity. The failed operation record is set to `retryable` for an error that proves no request left the process (`NEVER_DISPATCHED`, `ProvisioningError`, `CreateRefusedError`) and to `uncertain` otherwise (`record_failed_operation`).
4. `ContainerWorkflow#run` catches the activity error, runs `cleanup` (`run_cleanup`) and then `on_failure`, and fails.

No runtime retries a failed start. The only retry is of a single transient API call inside that call: `KubernetesRuntime#create_or_verify` repeats a create up to `CREATE_ATTEMPTS` times when `transient_error?` says the error is transient. Docker and runner runtimes retry nothing inside a phase. A transient error during cleanup defers the cleanup (`cleanup_pending`), as below; it never retries a start.

Tests: `test/integration/runner_failed_machine_test.rb`, `test/integration/hosted_runtime_unchanged_test.rb`.

### 2. Only a lack of capacity waits

`ContainerRuntime::CapacityError` is the only error that does not fail the phase. `AdmittedPhaseActivity#run` answers it with `{ "capacity_wait" => true }`: the operation record becomes `retryable`, the admission gets `wait_reason` (the error's `reason`) and `last_error`, and the admission is not released, so the reservation stays. `ContainerWorkflowV2#run_phase` sleeps `CAPACITY_RETRY_INTERVAL` and runs the same phase again. A phase that succeeds clears `wait_reason`.

The sources today:

- `Runners::Core::Allocation.acquire!` when every machine that can take a session is busy, or the runner is at its `max_environments` (`Runners::Reasons::CAPACITY`, `runner_capacity`), or the type's adapter has nothing to give (`ExhaustedError` of an integration, mapped to the same reason); when the runner's machines are all offline for a session that was already waiting and `Infrastructure::Gateway::Liveness::GRACE` has not passed (`Adapters::Manual#wait_for_environment!`); and while the platform makes the session's environment (`Runners::Errors::Pending`, `runner_provisioning`). The reservation is kept in each case.
- `KubernetesRuntime#create_container` for an exceeded namespace quota (`namespace_quota`), and `wait_for_pod_ready` for an unschedulable pod (`cluster_capacity`, raised in the wait of `start_container`).

`DockerRuntime` never raises it. The accepted reasons are `SessionAdmission::WAIT_REASONS`. A runner with no machine registered, every machine failed, or every machine offline for a session that was not waiting does not wait: the core raises `Errors::NoEnvironment`, and guarantee 1 applies. An environment that fails while it is made is not a wait either: guarantee 1.

### 3. The runtime's identity is persisted before the create

In the `create_container` phase, before `ContainerService` runs, `AdmittedPhaseActivity` writes `runtime_id` (`runtime.session_identity(session)`) and `runtime_kind` (the runtime's class name) on the admission. This is done for every runtime. Cleanup therefore finds what was created even when the answer to the create never arrived, and a failure or stop during the create still reaches `cleanup_session`. The container name the strategy chooses (`terminal-<route token>`) is the same identity on Docker; `RunnerRuntime` replaces its `runner-session-<id>` identity with the container's name once `container.start` answers, and checks that the answer names the session's own container.

Cleanup refuses to run on a different runtime than the one that created: it raises when `runtime_kind` differs from the class of `ContainerRuntime.for_session(session)`.

### 4. Cleanup always runs, and the slot is released only on proven absence

`ContainerWorkflow#run` runs `cleanup` after the phases whether they failed or not, and `run_cleanup_detached` runs it when the workflow is cancelled. `AdmittedPhaseActivity#cleanup`:

1. Marks the admission `stop_requested_at`, so later phases find a closed permit.
2. If the runtime is not ready (`cleanup_ready?` false), skips the runtime calls; otherwise collects outputs (`strategy.before_cleanup`) and calls `runtime.cleanup_session(runtime_id, failed:)`.
3. Ends the session with `Sessions::Lifecycle.finalize`.
4. Returns `cleanup_pending: true` while `runtime.session_absent?` is false. A deletion that is accepted is not proof of absence, so the workflow retries (`CLEANUP_RETRY_ATTEMPTS`, then leaves the rest to `SessionAdmissionReconciler`).
5. Releases the reservation (`SessionAdmissionService.release!`) only after absence is proven. An unresolved create or start operation holds the release until absence has held for `SessionAdmissionPolicy.pinned_release_window`.

A transient error from the runtime's API during cleanup (`runtime.transient_error?`) returns `cleanup_pending` instead of failing; any other error is raised.

### 5. A session's state is written only through `Sessions::Lifecycle`

Runtimes, the runner core, adapters and the activity do not change `TerminalSession#state`. The activity calls `Sessions::Lifecycle.start`, `finalize` and `slot_released`; `Core::Allocation.scan_contact!`, `Core::Registration` and the adapters' `end_registration!` call `Sessions::Lifecycle.fail_if`. `AASM`'s `no_direct_assignment` makes a direct write raise, and `test/services/sessions/lifecycle_ownership_test.rb` fails on a state event fired elsewhere. What runtimes do write on the session is not its state: `Core::Allocation.acquire!` sets `runner_environment_id`, and `Core::Allocation.scan_contact!` sets and clears a metadata mark (`mark_contact_lost!`).

### 6. An unreachable container is told apart from a failed command

`exec` reports a command's exit code. `exec!` raises `ContainerRuntime::ContainerUnreachableError` when the container cannot be reached: a missing container on Docker, an unreachable pod on Kubernetes, and on a runner an answer of `no_session_container` or `session_mismatch` (`RunnerRuntime::GONE`) or an expired op. `exec` on a runner answers `[[], [message], 1]` in those cases, as the hosted runtimes answer an exit code. Callers that must tell the two apart, such as `Sessions::LiveLogReader`, call `exec!`. `container_status` answers `:missing` for a container that is not there on every runtime.

Test: `test/services/container_runtime/runner_runtime_contract_test.rb`.

### 7. Contact loss with a runner's machine fails the session and keeps the slot

This holds for runner sessions, for any runner type. `ScanDeadContainersActivity` calls `Core::Allocation.scan_contact!` (given the session only: it reads the environment from it), which asks the runner's adapter (`Adapter#observe`) about the session's machine without sending an op. For `:unknown`, it fails the session through `Sessions::Lifecycle.fail_if` once the machine has been silent for `Infrastructure::Gateway::Liveness::GRACE` (15 minutes), unless the session already ended. A session that was not failed has the mark removed.

The failed session keeps its machine, and so its admission slot. `RunnerRuntime#cleanup_ready?` stays false while the session is contact-lost and its machine is not heard, so the cleanup waits (`cleanup_pending`) until the machine is heard again, then stops the container, resets the machine and releases the slot. The type decides whether the cleanup waits for a machine that is not heard (`Adapter#cleanup_waits_for_unheard?`: `true` for `manual`, where the operator's machine comes back with its containers). When the runner is revoked or deleted, `Store::Environments.let_go!` frees the machine at once, since it will never be heard again, and the core tells the relay.

### 8. One session per machine, and an op reaches the machine only while the session holds it

`Core::Allocation.acquire!` sets `runner_environments.current_session_id` under the machine's row lock (`Store::Environments`), with a unique index, so two sessions never hold one machine; two attempts of one session get the same machine. `Infrastructure::Operations::Queue.enqueue!` checks the hold under the same lock, so a session that has released its machine (or never had one) gets `no_session_container` from every `RunnerRuntime` call, and nothing is sent to the next session's machine.

### 9. The machine is freed only after a successful scrub or reset

`RunnerRuntime#cleanup_session` stops the container (skipped for an environment that is not heard when its type does not wait for it), then calls `Core::Allocation.release!`, which hands the environment to its adapter with a `ReleaseContext`. `Adapters::Manual#release!` runs `env.scrub` (runner policy `reuse`) or `env.reset` (policy `reset`, or any session that failed). A failed scrub is followed by a reset. `Store::Environments.free!` runs only after one of them succeeded. A reset that fails, or that a machine heard throughout its deadline did not answer, takes the machine out of rotation (`Adapters::Manual#fail!`); a session's outcome does not. A stale session (its workflow ended without cleanup) leaves the machine held: `CleanupStaleActivity` only fails the session, and a sweep every minute (`Core::Allocation.sweep_abandoned!`, which asks the machine's adapter, `Adapters::Manual#settle_abandoned!`) finds the machines held by a session that has ended and whose admission is released or absent. It sends them the `env.reset` as that session, frees the machine when it succeeds and fails it if it fails or expires. The sweep never waits for an op. A machine whose session's cleanup is alive (contact loss) is not touched. A reset nobody answered for a contact-lost session whose machine is not heard leaves the session holding the machine, as guarantee 7 says.

### 10. The create environment does not outlive the create

`ContainerService::CREATE_ONLY_KEYS` (environment variables, command, host config, labels and the rest of the spec) are removed from the phase state after each phase, so the secrets in the environment are not stored in the admission's `phase_state` or in Temporal's history. This holds for every runtime because it is done above them.

### 11. An environment fails only for its own failure, never for a session's outcome

`Adapter#fail!` is called for a failed reset (`Adapters::Manual#release!`, `Adapters::Manual#settle_abandoned!`), a check-in that reports missing prerequisites (`Core::Registration.check_in!`), a refresh token presented twice (`Core::Registration.refresh!`) and an environment that did not become ready (`Adapters::Provisioned#advance!`: a refused build, a failed install, a timeout). No count of failed sessions, and no stale session, fails an environment: `Store::Environments.free!` frees a `manual` machine once its reset or scrub succeeded, whatever the session's outcome, and a session's outcome is only which cleanup level the machine gets. A `failed` `manual` machine stays so until it is revoked, and its credentials are refused like a `gone` machine's; a failed provisioned environment is torn down and replaced. There is no Return to service. On `coder`, only these paths fail an environment: Coder refusing the build, a failed check or install (an interrupted one included), the build or boot timeout, no check-in in time, a preflight failure at check-in, a workspace silent past the contact-loss grace, and credential reuse. A session that ends, fails or is cancelled releases its environment, which begins its teardown as a matter of course, and the environment is never `failed` for it. The credentials of an environment that is `failed`, `tearing_down` or `gone` are refused (`RunnerEnvironment#out_of_service?`).

### 12. A runner's Revoke ends every environment through its adapter

`Core::Registration.revoke!` (one environment: a Revoke on the runner page) and `.unregister!` (the machine's own `unregister`), which run one private `end_registration!`, `.revoke_runner!` and `.delete_runner!` (every environment of a runner that is revoked or deleted) and `.finish_pending_retirements!` all call `Adapter#end_registration!`, then `Adapter#teardown!` and the relay's signals. A `manual` machine becomes `gone`; a provisioned environment is torn down and is `gone` when its machine is deleted. The adapter takes the runner lock with `Store::Locks.runner_shared!`, which accepts a retired runner, so a runner's own Revoke ends its machines without a `runner_revoked` refusal. The order of locks stays runner, environment, credentials. Only `Core::Registration` fires a runner's `revoke` event (`test/state_machines/runner_ownership_test.rb`).

### 13. A `fresh` environment is deleted, not scrubbed, and a minutely pass finishes what a session did not

A `coder` runner is `fresh` only: `Adapters::Coder` (through `Adapters::Provisioned#release!`) begins the teardown when the session's cleanup releases the environment, and `teardown!` deletes the workspace through the Coder integration at once, with no scrub and no reset. The environment is `gone` when Coder reports the workspace deleted. The deletion a session's own cleanup starts is never limited. `Core::Allocation.reconcile!` runs every minute after the health check (`Activities::RunnerHealth::ReconcileActivity`) for the environments the platform made, and only retries: it fails one that outlived `Settings.runners.bootstrap_timeout` under a session that no longer retries, begins the teardown of a `failed` one, asks again for a `tearing_down` one (a delete Coder refused stays `tearing_down`), and, for a `gone` one, asks the adapter once more so that a workspace locked by an allocate that was still in flight when the session ended is deleted and its hold released, never returned to the pool. Its own retries and sweeps are limited to `Settings.runners.max_teardowns_per_run` per pass. Tests: `test/services/runners/core/reconcile_test.rb`, `test/integration/runner_coder_session_test.rb`.

## Adding a runtime or a runner type

- A new runtime implements `BaseRuntime`, including `session_identity`, `session_absent?` and `cleanup_session`, and is chosen only in `ContainerRuntime.for_session`. It raises from the create or the wait on failure, raises `CapacityError` only for a lack of capacity, and does not retry a start.
- A new runner type adds `app/services/runners/adapters/<type>.rb` (a subclass of `Runners::Adapter`, or of `Adapters::Provisioned` for a type whose environments the platform makes), one entry in `Adapter::REGISTRY` (and in `Adapter::UNRELEASED_TYPES` until the form offers the type), and a row in `Infrastructure::ConfigSchema.record_rules`. It implements every method of the interface as the type behaves (a type that cannot do something answers so, as `Adapters::Manual#new_environment` answers `nil`; only an action with no meaning for the type, such as Rebuild on `manual`, raises `Errors::UnsupportedOperation`), keeps each method's kind of §7.2 (in-tx or outside), changes an environment's state only through `Infrastructure::Store::Environments`, and calls no core module and no layer above. `RunnerRuntime`, the core modules and the activities stay as they are and must keep guarantees 1, 2 and 7 to 9 and 11 to 13 for it. A type whose environments live on another service reaches it through one seam class under its adapter (`Adapters::Coder::Workspaces`), which names only that service's interface module and its public values and errors; `layering_test.rb` checks the list of constants an adapter may name.
- Nothing outside `adapters/` names the type: not the core, not `RunnerRuntime`, not a controller. `test/services/runners/layering_test.rb` holds the short list of places that may name one (the registry, the form's list of types) and fails on any other.
