# Runners: the layers and the adapter boundary

**Status:** proposed (task #308). Written against `origin/develop` and PR #920 (17c, task #305) at `57cd4565`. PR #920 is not merged and will not be merged as it is: 17c is reworked to this design once it is merged.
**Parent:** [`runner-coder.md`](runner-coder.md) §5, §6, §7.4, §8 and §14, which this document replaces where it says so (§12 below lists the edits made there). Background: [`DESIGN.md`](DESIGN.md).
**Scope:** design only. No application code, no runner (Go) code, no UI, no new runner type, no Coder adapter code. `docs/architecture/runtime-layers.md` describes the code as built, so the 17c rework updates it (§11.4 gives the text to write); this pull request does not.

## 1. Overview

17c works and passed QA, but runner types leak out of the adapters and the layers cannot be seen in the code. The hierarchy wanted is:

```
entry point (controller, Temporal activity, schedule, RunnerRuntime)
  → a use case (one verb, one module)
    → Adapter.for(runner)
      → the type's adapter method
        → infrastructure (locks, state, credentials, op queue, protocol helpers)
```

**Adapters call only downward. No code outside an adapter decides by runner type.** This document fixes the layers (§3), the layout of `app/services/runners/` (§4), the complete adapter interface (§5), who owns locks and state changes (§6), where shared errors and constants live (§7), the entry points (§8), the type checks that remain and why (§9), the boundary with the Coder services (§10) and the rework (§11).

**No behaviour change.** `manual` runners run in production for companies on `external_runners`. The `manual` suites (`machines_test`, `runner_session_launch_test`, `runner_failed_machine_test`), the `register` conformance fixtures and the guarantees 1 to 12 of `runtime-layers.md` hold. Every move below is a move of code, a rename, or a change in which class calls which. Two behaviour-relevant details are named in §11.3 and §13.

### What PR #920 does today, in the terms of this design

| Problem found in #920 | Where | Fixed by |
|---|---|---|
| Type checks outside adapters: `manual?`, `coder?`, `origin_allocated?` | `Credentials.mint_registration!`, `MachineRegistration`, `RunnerMachinesList`, `Registration.lock_bound_environment!`, `Credentials.lock_bindable_environment!`, the `Runner` model | §5.3, §9 |
| An optional mode parameter picks a behaviour | `mint_registration!(…, environment: nil)` | two functions, one per behaviour (§5.3) |
| Generic code uses the `manual` helper `Machines` | `Allocator`, `Resolver`, `AdmittedPhaseActivity` | `Runners::Reasons` and `Runners::Errors` (§7) |
| Calls go upward | adapters call `Allocator.transition!`/`free!`; `ManualAdapter` calls the runtime it is passed and `ContactLoss.lapsed?`; `Provisioning` ↔ adapter; `Credentials.rotate!` calls `Allocator.fail!` | §3, §5, §6 |
| Four places change an environment's state | `Allocator.transition!`, `Registration.fill_environment!`, `CheckIn.arrive!`, the adapters' `end_registration!` | one owner, `Infrastructure::Environments.apply!` (§6) |
| A hidden entry point | `Runner` `after_save` callbacks call `Revocation.end_sessions!` | `UseCases::RetireRunner` (§8.2) |
| 33 (46 with 17c) files at one level | `app/services/runners/` | §4 |

## 2. Approach, and the alternatives considered

**Chosen: four layers with a one-way rule, adapters as classes under `adapters/<type>`, infrastructure that knows nothing of adapters, and one owner of every environment state change.**

| Alternative | Rejected because |
|---|---|
| Keep `Runners::Allocator` as the one service and only move the type checks into adapter methods | Leaves the cycles of #920 (`Allocator` ↔ adapter, `Provisioning` ↔ adapter, runtime ← adapter). The layers would still not be visible in the code |
| Adapters receive a context object that exposes the allocator (`adapter.release!(env, session, allocator:)`) | The same upward call, passed as an argument. `ManualAdapter#release!(runtime:)` is exactly this and is what the task asks to remove |
| One class per use case with `#call` and instance state | The project's runner services are `module_function` modules with named parameters (`Registration`, `Operations`, `Credentials`, implementation-patterns "A service takes named parameters"). A use case keeps that shape |
| A `Runners::Adapters::Base` with every method defaulted | A default hides a type that forgot a method. The existing rule stays: each method is implemented per type, and the interface raises `NotImplementedError` |
| Keep the `Runner` `after_save` callbacks (revoke credentials, end sessions) | Two entry points (`revoke`, `soft_delete!`) reach the same code through a model callback. §8.2 |

## 3. The layers

```
 L1  Entry points         controllers · Temporal activities and workflows · schedules · ContainerRuntime::RunnerRuntime
      │ call
 L2  Use cases            Runners::UseCases::*     one verb each; owns the transaction, the lock order, the generic decision
      │ call
 L3  Adapters             Runners::Adapters::*     what is specific to one runner type; one directory per type
      │ call
 L4  Infrastructure       Runners::Infrastructure::*   locks, the environment's state, credentials, op queue, protocol helpers
      │
     Models, state machines (RunnerEnvironment, RunnerEnvironmentStateMachine, Runner, TerminalSession …)
```

| Layer | Decides | Does not decide |
|---|---|---|
| L1 entry point | Turns a request, an activity input or a session into named parameters; maps a named error to a status or to a Temporal error; on the session path, how a container call is carried out (`RunnerRuntime`) | Anything about an environment's state, a hold, a credential or a runner's status: it calls a use case |
| L2 use case | What is generic to every type: the order of locks, the retired-runner refusal, the `max_environments` count, the idempotence of a retried acquire, the capacity wait, the grace of contact loss, which refusals a registration raises. It calls `Adapter.for(runner)` once and then the adapter's method | Anything that depends on the type. It never reads `runner_type`, `origin`, a capability or a policy |
| L3 adapter | What the type does: how an environment comes into being, how it is made ready, what happens to it after a session, when it fails, how it ends, how its health is read | A lock order, a hold, a count, a session's state, a transaction around several environments |
| L4 infrastructure | Mechanism with no type: `Environments` takes the environment's row lock and is the only code that fires `RunnerEnvironmentStateMachine` events; `Locks` takes the runner's; `Credentials` mints, issues and revokes; `Operations` queues and awaits | Which type is calling. It never references `UseCases` or `Adapters` |

**The call rule.** A layer calls the layers below it and nothing above. Specifically:

1. L3 calls L4, the models, and other domain services outside `Runners` (`Sessions::Lifecycle.fail_if`, `Coder::*`). It never calls L2, and it never takes the runtime as an argument.
2. L4 calls only models and other L4 modules. It raises named errors; it never calls an adapter.
3. L2 calls L3 through `Adapter.for(runner)` and L4. **A use case does not call another use case.** What two use cases share goes down to L4 (for example the check that a runner is not retired, `Infrastructure::RunnerStatus.check!`).
4. L1 calls L2. It may also call L4 modules that change no environment, no hold and no credential: the op queue and protocol helpers (`Operations`, `ResultUploads`, `Proxy`, `Version`, `ProtocolSchema`, `Liveness`, `RelayRoute`, `Tunnel*`, `Release`), and read the models and their scopes (`RunnerEnvironment.held_by(session)`). Anything that changes an environment, a hold, a credential or a runner's status goes through a use case.
5. What an adapter needs from the layer above arrives as **a value or a callable the entry point owns**, never as the object: the release gets `ReleaseContext` (a deadline, a scrub image, an `on_wait` callable) in place of `runtime:` (§5.4).

`test/services/runners/layering_test.rb` (§11.5) enforces rules 1, 2 and 3 by reading the source, so a violation fails CI.

### 3.1 The call graph per entry point

Each line is an entry point of the table in the task. `→` is a call; `⇢` is an injected value or callable.

```
Machine registration     RegistrationsController#create
                         → UseCases::RegisterMachine
                           → Infrastructure::Locks.live_runner_shared!
                           → Adapter#lock_registration_target!      (env row lock; second in the order)
                           → Infrastructure::Credentials (lock the token; third)
                           → Adapter#register_machine!              (creates the row, or fills the platform's row)
                             → Infrastructure::Environments.create! | .apply!
                           → Infrastructure::Credentials.issue_pair!, Liveness.record!

Token minting (operator) RunnerRegistrationTokens#render_registration_token
                         → UseCases::IssueRegistration → Adapter#issue_registration! → Credentials.mint_unbound_registration!
Token minting (platform) Adapter#inject_bootstrap (inside Adapter#advance!) → Credentials.mint_bound_registration!

Check-in                 CheckInsController#create
                         → UseCases::CheckIn → Environments.locked → Adapter#fail! | Adapter#check_in!
                           → (after commit) Adapter#teardown!

Credential refresh       TokensController#create
                         → UseCases::RefreshCredentials → Credentials.rotate_pair! (primitive)
                           → on reuse: Adapter#fail!  → (after commit) Adapter#teardown!

Runner revoke / delete   RunnersController#revoke | #destroy
                         → UseCases::RetireRunner → Runner revoke event + Credentials.revoke_all!   (one transaction)
                           → (after commit) sessions end: Environments.let_go! + Sessions::Lifecycle.fail_if
                           →                Adapter#end_registration! per environment → Adapter#teardown!

Machine revoke / unregister
                         MachinesController#revoke | RegistrationsController#destroy
                         → UseCases::EndRegistration → Adapter#end_registration! → Adapter#teardown!

Session start            RunnerRuntime#create_container
                         → UseCases::AcquireEnvironment
                           → Locks.runner_for_update! → Environments (take / create!) → Adapter#new_environment | #wait_for_environment!
                           → (outside the lock) Adapter#advance!   → Adapter#provision | #prepare | #inject_bootstrap (provisioned types)

Session end              RunnerRuntime#cleanup_ready? | #cleanup_session
                         → UseCases::ReleaseEnvironment.ready? | .stop_first? | .call
                           → Adapter#cleanup_waits_for_unheard?  | Adapter#release!(environment, session, ReleaseContext ⇢)
                             → Infrastructure::Operations.run! → Environments.free! | Adapter#fail!
                           → (after commit) Adapter#teardown!

Abandoned sessions       SettleAbandonedActivity → UseCases::SweepAbandoned → Adapter#settle_abandoned!
Contact loss             ScanDeadContainersActivity → UseCases::ContactLoss → Adapter#observe → Sessions::Lifecycle.fail_if → Environments.let_go! (retired runner)
Launch check             SessionService, WorkflowService → UseCases::Resolver → Adapter#launch_refusal
Health                   RunnerHealth::CheckActivity → UseCases::HealthCheck → Adapter#check_health
Runner form, save        controllers → UseCases::Form, UseCases::Save → Adapter#capabilities, ConfigSchema
Machines list            RunnerMachinesList → UseCases::ListEnvironments → Adapter#listed_environments, #machine_counts
```

Before and after, for the two paths of the task that made cycles:

```
today   RunnerRuntime → Allocator.acquire! → Adapter#advance! → Provisioning.advance! → adapter.provision … → Allocator.transition!
                        RunnerRuntime#cleanup_session → Allocator.release! → ManualAdapter#release!(runtime:) → runtime.lifecycle_op → Operations → Allocator.free!
target  RunnerRuntime → UseCases::AcquireEnvironment → Adapter#advance! (Provisioned: the step machine, itself) → Infrastructure::Environments
                        RunnerRuntime → UseCases::ReleaseEnvironment → Adapter#release!(…, ReleaseContext) → Infrastructure::Operations, Environments
```

## 4. The layout of `app/services/runners/`

Directories are Zeitwerk namespaces. Class names follow the path. A rename is a `git mv` plus a constant rename, with no logic change (§11.2).

```
app/services/runners/
  adapter.rb                       Runners::Adapter        the interface, Adapter.for / for_type / available_types, REGISTRY, Health, Refusal, ReleaseContext
  capabilities.rb                  Runners::Capabilities   what an adapter answers for `capabilities` (data)
  reasons.rb                       Runners::Reasons        wait and refusal reasons shared by every type (§7)
  errors/
    no_environment.rb              Runners::Errors::NoEnvironment     was Machines::NoMachine
    pending.rb                     Runners::Errors::Pending           was Allocator::Pending
    provision_error.rb             Runners::Errors::ProvisionError
    unsupported_operation.rb       Runners::Errors::UnsupportedOperation
    refused.rb                     Runners::Errors::Refused           was Resolver::Refused (the old constant stays as an alias)
  use_cases/                       L2
    acquire_environment.rb         from Allocator.acquire!, take!, make!
    release_environment.rb         from Allocator.release!, and RunnerRuntime's cleanup decisions
    sweep_abandoned.rb             from Allocator.sweep_abandoned!
    register_machine.rb            from Registration.register!
    end_registration.rb            from Registration.unregister!, .revoke!
    issue_registration.rb          from MachineRegistration
    check_in.rb                    from CheckIn
    refresh_credentials.rb         from Credentials.rotate!
    retire_runner.rb               from Revocation and the Runner after_save callbacks, soft_delete!
    contact_loss.rb                from ContactLoss
    resolver.rb                    from Resolver (status check moves to Infrastructure::RunnerStatus)
    selection.rb                   from Selection
    health_check.rb                from HealthCheck
    form.rb, save.rb               from Form, Save
    list_environments.rb           from RunnerMachinesList and Runner#machine_counts
  adapters/                        L3, one directory per type
    manual.rb                      Runners::Adapters::Manual         was ManualAdapter
    manual/availability.rb         Runners::Adapters::Manual::Availability   was Machines (availability, unavailable_message)
    provisioned.rb                 Runners::Adapters::Provisioned    abstract base of the platform-made types; was Provisioning (§5.5)
    coder.rb, coder/…              17d. Runners::Adapters::Coder < Provisioned
  infrastructure/                  L4
    environments.rb                Runners::Infrastructure::Environments    the one owner of an environment's row, hold and state events (§6)
    locks.rb                       Runners::Infrastructure::Locks           the runner row's locks, and the lock order in one place
    runner_status.rb               Infrastructure::RunnerStatus             was Resolver.check_status!
    credentials.rb                 Infrastructure::Credentials              (§5.3, §6)
    operations.rb                  Infrastructure::Operations (+ ::Outcome, .run!)
    result_uploads.rb, liveness.rb, relay_signals.rb, relay_route.rb, relay_checks.rb,
    release.rb, version.rb, tunnel.rb, tunnel_ticket.rb, proxy.rb, protocol_schema.rb,
    config_schema.rb, machine_install_script.rb
```

**Every file of PR #920 has a home:**

| #920 file | Home |
|---|---|
| `adapter.rb`, `capabilities.rb` | stay at the top: the interface and its data |
| `provision_error.rb`, `unsupported_operation.rb` | `errors/` |
| `machines.rb` | split: `NoMachine` → `errors/no_environment.rb`; `UNREACHABLE`, `RUNNER_CAPACITY` → `reasons.rb`; `availability`, `unavailable_message` → `adapters/manual/availability.rb`; `label` → `RunnerEnvironment#label`; `failure_text` → `Operations::Outcome#failure_text` |
| `manual_adapter.rb` | `adapters/manual.rb` |
| `provisioning.rb` | `adapters/provisioned.rb` (the step machine becomes the base class's `advance!`) |
| `allocator.rb` | `use_cases/acquire_environment.rb`, `release_environment.rb`, `sweep_abandoned.rb`; `transition!`, `free!`, `let_go!`, `held_by` → `infrastructure/environments.rb` |
| `registration.rb` | `use_cases/register_machine.rb`, `end_registration.rb`; row creation and filling → `Adapters::Manual#register_machine!`, `Adapters::Provisioned#register_machine!` |
| `machine_registration.rb` | `use_cases/issue_registration.rb` |
| `check_in.rb`, `contact_loss.rb`, `resolver.rb`, `selection.rb`, `health_check.rb`, `form.rb`, `save.rb` | `use_cases/` under the same names |
| `revocation.rb` | `use_cases/retire_runner.rb` |
| `credentials.rb` | `infrastructure/credentials.rb`; `rotate!` splits (§5.3) |
| `operations.rb`, `result_uploads.rb`, `liveness.rb`, `relay_signals.rb`, `relay_route.rb`, `relay_checks.rb`, `release.rb`, `version.rb`, `tunnel.rb`, `tunnel_ticket.rb`, `proxy.rb`, `protocol_schema.rb`, `config_schema.rb`, `machine_install_script.rb` | `infrastructure/` |

Tests mirror the layout: `test/services/runners/use_cases/`, `adapters/`, `infrastructure/`, with the existing files moved and renamed (`machines_test.rb` → `adapters/manual/availability_test.rb` plus the use-case tests that cover its acquire cases; the suites named in §1 keep their names and paths).

## 5. The adapter interface, complete

`Runners::Adapter` declares every method and raises `NotImplementedError`. Each is implemented per type, and a type that cannot do something answers so (`ManualAdapter#new_environment` is `nil`); only an action with no meaning for the type raises `Errors::UnsupportedOperation` (Rebuild on `manual`). A method that changes state is **state-only and safe inside a caller's transaction**: no HTTP, no SSH, no wait. IO is the separate `teardown!`, which a use case calls after the commit. A method of the start path that does IO (`advance!`, `release!` on `manual`, `settle_abandoned!`) is called outside every lock of ours.

### 5.1 The registry

`Adapter.for(runner)` and `Adapter.for_type(type)` are the one place that maps a type to a class. `REGISTRY` holds `"manual" => "Runners::Adapters::Manual"`; 17d adds `coder`. A type without an entry raises `Adapter::UnavailableType`.

### 5.2 The methods, and who calls each

| Method | Purpose | Called by |
|---|---|---|
| `capabilities(runner)` | `Capabilities` (provisionable, rebuildable) | `Form`, `Save` |
| `check_health(runner, now:)` | `Health(status, reason)`, no outbound call for `manual` | `HealthCheck` |
| `observe(environment, now:)` | `:running`, `:unknown`, `:missing` | `ContactLoss` |
| `launch_refusal(runner, pick_from:)` | `nil` or `Refusal(reason, message)` | `Resolver` |
| `listed_environments(runner)` | the rows the runner page lists (`manual`: all; others: the Environments section of 17e) | `ListEnvironments` |
| `machine_counts(runner)` | `{ busy:, total: }` or `nil` | `ListEnvironments` |
| `issue_registration!(runner, created_by:)` | the token an operator installs a machine with. `manual` mints one unbound; a type whose environments the platform makes raises `UnsupportedOperation` ("Only a manual runner registers machines.") | `IssueRegistration` |
| `lock_registration_target!(credential)` | locks the row the token is bound to and checks it may be filled; `nil` for a type whose machines register themselves. Raises `Credentials::Refused("invalid_token")` | `RegisterMachine` |
| `register_machine!(credential, target, attributes)` | `manual`: creates the row. Provisioned: fills `target`. Returns the environment; raises `Credentials::Refused("invalid_registration")` | `RegisterMachine` |
| `check_in!(environment)` | the machine reported in and its preflight passed. `manual`: nothing (a registered machine is in service). Provisioned: `check_in` event (`booting → idle`) | `CheckIn` |
| `end_registration!(environment, ended_by:)` | credentials revoked, relay signalled, a live session failed with the message that names the machine, the row leaves service. `manual`: `unregister`. Provisioned: `begin_teardown` | `EndRegistration`, `RetireRunner` |
| `new_environment(runner)` | attributes of a row the platform makes for a session, or `nil` | `AcquireEnvironment` |
| `wait_for_environment!(runner, session)` | when none is free and none can be made: raises `CapacityError` (a wait) or `Errors::NoEnvironment` | `AcquireEnvironment` |
| `advance!(environment)` | one step toward ready: `:ready` or `:pending`, or raises `ProvisionError` or `CapacityError` | `AcquireEnvironment` (outside the runner lock) |
| `cleanup_waits_for_unheard?(environment)` | whether a cleanup waits for an environment that is not heard | `ReleaseEnvironment` |
| `release!(environment, session, context)` | the session is done with the environment. `manual`: scrub or reset, then free, or fail. Provisioned: `begin_teardown`. Does not count the session's outcome | `ReleaseEnvironment` |
| `fail!(environment, reason, holder: nil)` | the environment itself failed. `manual`: `mark_failed`. Provisioned: `mark_failed`, `begin_teardown`. With a `holder`, only while that session still holds it | `CheckIn`, `RefreshCredentials`, and the adapter's own `release!` and `settle_abandoned!` |
| `teardown!(environment)` | **the IO of leaving service**, after the state change committed. `manual`: nothing. Coder (17d): `Coder::Allocator#delete(holder:)`, `finish_teardown` on `:gone`. Idempotent | every use case that called `fail!`, `release!` or `end_registration!`, and 17d's reconciler |
| `rebuild!(environment)` | replace a failed environment. `manual`: raises `UnsupportedOperation`. Provisioned: `begin_teardown` | the Rebuild action (17e) through a use case |
| `settle_abandoned!(environment_id)` | one environment held by a session whose cleanup will never run: `:released`, `:failed`, `:reset_sent` or `:untouched`. Never waits for an op | `SweepAbandoned` |

The registration trio replaces `Registration.register!`'s branch on whether the token is bound to a row. `RegisterMachine` asks the adapter, in the order of the locks, and has no `if`.

### 5.3 Token minting and registration, with no type check and no mode parameter

`Credentials.mint_registration!(runner, created_by:, environment: nil)` had two behaviours chosen by an optional argument and checked with `manual?` and `coder?`, and was called from two layers. It becomes two functions of L4, each with one behaviour and no check of the type:

```ruby
Credentials.mint_unbound_registration!(runner, created_by:)   # one machine per use; runner locked, live
Credentials.mint_bound_registration!(environment)             # the environment's own token, once
```

`mint_bound_registration!` checks what the row is, not what the runner is: the environment belongs to the runner, is `provisioning`, and has no registration credential yet (`ArgumentError` otherwise, as today). The `origin_allocated?` check goes: the states of the two arms never mix (a `manual` row is `registered`, never `provisioning`), so the state is the whole condition. Only an adapter calls them: `Adapters::Manual#issue_registration!` calls the first, and `Adapters::Provisioned`'s `inject_bootstrap` of a type calls the second. A runner of the wrong type for a caller cannot reach the wrong function, because the callers are the adapter methods.

`Credentials.rotate!` mixed a primitive (rotate the pair, detect reuse) with a decision (fail the environment). It splits: `Credentials.rotate_pair!(credential)` returns `:rotated`, `:reuse_detected` or `:refused` and revokes the family, all under the runner → environment → credential locks it takes; `UseCases::RefreshCredentials` calls it, then `Adapter#fail!(environment, REUSE_DETECTED)` on reuse, then `teardown!` after the commit, and raises `Credentials::Refused`. For `manual` the order of effects is the same as today: the revocation and the `failed` state commit together, because `fail!` is state-only and runs inside the same transaction (`RefreshCredentials` opens it and `rotate_pair!` joins it).

### 5.4 `ReleaseContext`, in place of `runtime:`

```ruby
Adapter::ReleaseContext = Data.define(:failed, :scrub_image, :deadline_at, :on_wait)
```

`RunnerRuntime#cleanup_session` builds it from what it already knows: `failed`, `scrub_image(session)`, the lifecycle deadline (`deadline_at(nil, true)`, which reads the Temporal activity), and `method(:on_wait)` (heartbeat and cancellation). `Adapters::Manual#release!` runs its ops with `Infrastructure::Operations.run!(environment, session, op:, payload:, deadline_at:, on_wait:)`, which is `enqueue!` plus `await` plus an `Outcome` (the class moves from `RunnerRuntime::Outcome` to `Operations::Outcome`; `RunnerRuntime#call` uses it too). Nothing in an adapter references a runtime.

### 5.5 `Adapters::Provisioned`, the base of the platform-made types

`Provisioning.advance!(environment, adapter)` called `adapter.provision`, which called `Provisioning.record_external_id!`, which is a cycle between a service and an adapter. It becomes an abstract class, `Adapters::Provisioned < Adapter`, whose `advance!` is the step machine of runner-coder.md §5.2 unchanged (one step per call, decided by the state, each idempotent, the clock of `Settings.runners.bootstrap_timeout` from the first `external_id`). It is a template method: the hooks are the subclass's.

| `Provisioned` implements | The subclass supplies |
|---|---|
| `advance!`, `check_in!`, `lock_registration_target!`, `register_machine!` (§8.4 of runner-coder.md), `release!`, `fail!`, `end_registration!`, `cleanup_waits_for_unheard?` (`false`), `rebuild!`, `record_external_id!` | `provision(env)`, `prepare(env)`, `inject_bootstrap(env)`, `teardown!(env)`, `new_environment`, `wait_for_environment!` (the default is the generic capacity wait), `capabilities`, `check_health`, `observe`, `launch_refusal`, `issue_registration!` (raises), `listed_environments`, `machine_counts` |

Inheritance is inside one layer: the base and the subclass are one object, and both call L4 only. `Adapters::Manual` does not inherit from it, because its arm shares nothing with the platform-made one. The test adapter of 17c, `FakeProvisionedAdapter`, is a subclass of `Provisioned`, registered in the test only, so the base class and its state transitions are exercised before any Coder code exists.

## 6. Who owns locks and state changes

### 6.1 The lock order, in one place

The order stays **runner → environment → credentials**. `Infrastructure::Locks` is the only code that locks a runner row and documents the order:

| Function | Lock | Used by |
|---|---|---|
| `Locks.runner_for_update!(id)` | the runner `FOR UPDATE` (serial count of `acquire!`) | `AcquireEnvironment` |
| `Locks.live_runner_shared!(id)` | `FOR SHARE`, refuses a retired runner (`runner_revoked`) | `RegisterMachine`, `Credentials` issuers |
| `Locks.runner_shared!(id)` | `FOR SHARE`, accepts a retired runner (the teardown lock path of runner-coder.md §6.1) | `Environments.locked_under_runner` |

These replace `Credentials.lock_runner!`, `lock_live_runner!` and the `FOR UPDATE` in `Allocator`. Two functions with optional modes would repeat the mistake of §5.3, so there are three.

### 6.2 `Infrastructure::Environments`

The adapters changed an environment through `Allocator.transition!`, which was above them. The mechanism moves down, to a module that no layer above is part of:

```ruby
Environments.locked(environment, holder: nil) { |locked| … }       # row lock, re-read, and with a holder only while that session holds it. nil when gone or lost
Environments.locked_under_runner(environment) { |locked| … }       # Locks.runner_shared!, then the row. For ending a registration
Environments.apply!(environment, *events, reason: nil, holder: nil) # the only code that fires the state machine's events
Environments.create!(runner:, attributes:, holder: nil)            # the only insert of a row
Environments.free!(environment, session)                           # the hold goes; the environment stays in service
Environments.let_go!(session)                                      # the hold goes for a retired runner's session
```

**One owner for state events.** `apply!` fires `finish_build`, `check_in`, `begin_teardown`, `finish_teardown`, `mark_failed` and `unregister`, in the order given, each only when its `may_<event>?` is true, under the row lock, saved (so the model's callbacks tell the relay), and returns the locked row. It replaces the four places of #920:

| Place in #920 | After |
|---|---|
| `Allocator.transition!` (adapters, `Provisioning`) | `Environments.apply!` |
| `Registration.fill_environment!` (`finish_build`) | `Adapters::Provisioned#register_machine!` calls `apply!(target, :finish_build)`; it re-reads under the lock, so the register race of runner-coder.md §8.4 is unchanged |
| `CheckIn.arrive!` (`check_in`) | `Adapter#check_in!` → `apply!(environment, :check_in)` |
| the adapters' `end_registration!` | `apply!(environment, :unregister, reason: ended_by)` (`manual`) or `apply!(environment, :begin_teardown, reason: ended_by)` |

`test/state_machines/runner_environment_ownership_test.rb` fails when an event of `RunnerEnvironmentStateMachine` (`finish_build!`, `check_in!`, `begin_teardown!` and the rest, with or without the bang) appears outside `infrastructure/environments.rb`, as `lifecycle_ownership_test.rb` does for sessions.  A direct write of `state` is already forbidden by the patterns document's anti-pattern. `RunnerEnvironment` attributes that are not state (a check-in's `os`, `arch`, `facts`, versions, `display_name`, `external_id`, `boot_started_at`) are written by the use case or the adapter that owns the step, under `locked`.

**An adapter takes the row lock without the allocator.** It calls `Environments.locked(environment, holder:)` or `apply!`, both of L4. `Allocator.transition!`'s caller contract is kept: the block does no IO.

### 6.3 What is the use case's, what is the adapter's

- The use case holds the **transaction** that spans more than one environment or more than one table (the credential refresh, the register, the runner's retirement) and takes the **runner's** lock.
- The adapter holds the **environment's** lock through `Environments` and decides the **event**.
- A hold (`current_session_id`) is set by `AcquireEnvironment` (through `Environments.create!` and the `free`-scope take) and cleared by `Environments.free!`, `let_go!`, or by an event that clears it (`record_departure`, `record_teardown`, `record_failure` already do). An adapter never writes `current_session_id`.
- The session's state is `Sessions::Lifecycle`'s (guarantee 5). No L3 or L4 code fires a session event except through `Sessions::Lifecycle.fail_if`, as `end_registration!` does today.

## 7. Errors and constants shared by every type

| Today | Becomes | Why there |
|---|---|---|
| `Machines::NoMachine` | `Runners::Errors::NoEnvironment` (`reason` is `Reasons::UNREACHABLE`) | `AdmittedPhaseActivity` rescues it for every type; the name says "environment", not "machine". The message text does not change |
| `Machines::RUNNER_CAPACITY`, `Allocator::RUNNER_CAPACITY` | `Runners::Reasons::CAPACITY` (`"runner_capacity"`) | one definition; `SessionAdmission::WAIT_REASONS` reads it |
| `Allocator::RUNNER_PROVISIONING` | `Reasons::PROVISIONING` | same |
| `Machines::UNREACHABLE`, `Resolver::UNREACHABLE` | `Reasons::UNREACHABLE` | `Resolver`, `NoEnvironment`, the manual adapter's refusal |
| `Resolver::UNAVAILABLE`, `FORBIDDEN`, `REASONS` | `Reasons::UNAVAILABLE`, `FORBIDDEN`, `Reasons::LAUNCH_REFUSALS` (`Resolver::REASONS` stays as an alias) | |
| `Allocator::Pending` | `Errors::Pending < ContainerRuntime::CapacityError` | raised by `AcquireEnvironment` |
| `Runners::ProvisionError`, `UnsupportedOperation` | `Errors::ProvisionError`, `Errors::UnsupportedOperation` | |
| `Resolver::Refused` | `Errors::Refused`, with `Resolver::Refused = Errors::Refused` kept so the callers (`SessionService`, `WorkflowService`) do not change | `RunnerStatus.check!` (L4) raises it and a use case must not depend on another use case |
| `Credentials::Refused` | stays | the gateway maps it to a status (`REFUSAL_STATUS`); the patterns document names it |

`Reasons` is plain data with no dependency, so a model (`SessionAdmission`) may read it, as `Runner` reads `ConfigSchema`. `ContainerRuntime::CapacityError` stays where it is: it is the platform's one wait signal, and adapters and use cases may raise it.

## 8. Entry points made explicit

### 8.1 The table

Every row of the task's table now ends in a use case: see §3.1. The rows that matched the hierarchy (machine revoke, unregister, launch check, health, runner form) keep their shape and change only the module name.

### 8.2 Runner revoke or delete

**It stops being a model callback.** `Runner` has two `after_save` callbacks on `saved_change_to_status?(to: "revoked")`: `revoke_credentials` and `end_sessions` (which defers `Revocation.end_sessions!` to after all transactions commit). The entry points are two controller actions (`revoke`, and `destroy` through `soft_delete!`), and the callback made the second one invisible. They become `UseCases::RetireRunner.revoke!(runner)` and `.delete!(runner)`:

1. One transaction: fire the `revoke` event (the runner's row is locked by its own UPDATE, as the comment on the callback requires), `Credentials.revoke_all!(runner)` (same transaction, so no pair issued concurrently survives; issuers lock the runner first), and for `delete!` set `deleted_at`.
2. After all transactions commit (`ActiveRecord.after_all_transactions_commit`, as the callback did): signal the relay for every environment, end each live session (`Environments.let_go!`, `Sessions::Lifecycle.fail_if`, the message of `Revocation.message`), call `Adapter#end_registration!(environment, ended_by: REVOKED)` for every environment not `gone`, then `teardown!`. A failure on one session or environment is logged and reported, and the loop goes on, as today.

`RunnerStateMachine#soft_delete!` is removed. A test (`runner_ownership_test.rb`, the same pattern as §6.2) fails when the `revoke` event of `Runner` is fired outside `UseCases::RetireRunner`, so a console or a test cannot end a runner's registration by accident. The model keeps `revoked?`, `retired?` and the other predicates.

**Why not keep the callback.** The callback is the one place where a state change on a model starts a cascade across sessions, credentials and the relay, and it is reachable from any code that saves a runner. The two entry points are in controllers that already call a service; one more call is cheap, and the ownership test closes the gap.

## 9. Every `runner_type` and `origin` check outside an adapter

| Place | Check | Disposition |
|---|---|---|
| `Credentials.mint_registration!` | `manual?`, `coder?` | **Removed.** Two functions, §5.3 |
| `MachineRegistration.issue!` | `manual?` | **Removed.** `Adapter#issue_registration!`. The runner-release check (`no_runner_release`) runs first, then the adapter, so no token is minted for a refused request. For a type that registers no operator machine the refusal order is `no_runner_release` before `runner_not_manual`. This is not observable: no such type is creatable before 17e |
| `RunnerMachinesList` | `manual?` | **Removed.** `Adapter#listed_environments` |
| `Runner#machine_counts` | `manual?` | **Removed.** `Adapter#machine_counts` through `ListEnvironments` |
| `Registration.lock_bound_environment!` | `origin_allocated?` | **Removed.** `Adapter#lock_registration_target!`; the `Provisioned` one checks `being_built?` only (the state arms never mix) |
| `Credentials.lock_bindable_environment!` | `origin_allocated?` | **Removed.** `mint_bound_registration!` checks `provisioning` and the runner (§5.3) |
| `Registration.register!` | whether the token is bound to a row | **Removed.** The adapter trio of §5.2 |
| `Runner` validations | `manual?`/`coder?`: `max_environments` absence, `reuse_policy` inclusion, `integration` presence and absence, `integration_usable`; `DEFAULT_REUSE_POLICY[runner_type]` | **Moved to data.** `ConfigSchema` already holds per-type rules as data and pure functions, which the patterns document allows a validation to call. They become one table, `ConfigSchema.record_rules(type)` (`max_environments`, `reuse_policy` values and default, `integration`), and the model calls one function. Not an adapter method, because a type with no registered adapter (`coder` until 17d) must still validate, as the model suite for `coder` does today with the test adapter. `Runner#integration_usable` reads the runner's own association and stays |
| `Integration#coder?` and its uses in `app/resources`, `personal_tools`, `coder/*` | the integration's provider, not a runner's type | Out of scope: not a runner type |
| `ConfigSchema.for_type`, `Adapter.for_type`, `Form.runner_types` | a type is the key of a table or of the registry | Justified: the registry and the data tables are where a type is allowed to be named |
| `RunnerResource`, `RunnerSummaryResource`, `RunnerBadgeResource` | expose `runner_type` | Justified: data for the UI, no decision |
| `Save` | `runner.runner_type.present?` for the "not available yet" message | Justified: presence, not the value |
| `RunnerEnvironment` | `validates :display_name, presence: true, if: :origin_registered?` | Justified: an invariant of the row's own column, set by the adapter that created it. It does not read the runner's type |
| `RunnerEnvironment#being_built?`, `in_service?`, `out_of_service?`, the `free` scope | states | Not a type check: the state arms never mix, and these predicates are the one definition the patterns document names |
| `ScanDeadContainersActivity#bringing_up?` | `being_built?` | Same: a state. The scan reaches the adapter through `UseCases::ContactLoss`, no longer directly |
| The frontend (`runnerType`, capabilities) | | Out of scope (no UI here); 17e reads `capabilities` and `listed_environments`, not the type |

After the rework `rg 'runner_type|manual\?|coder\?|origin_(allocated|registered)' app/services/runners app/controllers app/temporal app/services/container_runtime` finds only the rows marked Justified, and the layering test (§11.5) holds the allowlist.

## 10. The boundary with the Coder services

`app/services/coder` is **below** the runner adapters, and nothing in it knows runners. `Runners::Adapters::Coder` (17d) is the only code of `Runners` that calls it, and calls only this:

| Call | Used for | Returns / raises, mapped by the adapter |
|---|---|---|
| `Coder::LockService::Holder.environment(environment.id)` | the holder of the explicit hold | a value (17b) |
| `Coder::Allocator.new(integration:, holder:).allocate(wait: false)` | `provision`, `prepare` | `Result(:ready \| :pending, workspace, message)`; `ExhaustedError` → `ContainerRuntime::CapacityError` (`Reasons::CAPACITY`); `WorkspaceService::OperationError`, `QuotaError` → `Errors::ProvisionError` with Coder's message |
| `Coder::Allocator#delete(holder:)` | `teardown!` | `:pending`, `:gone` |
| `Coder::SshRunner#exec(workspace_name:, …)` | the checks and the install in `inject_bootstrap` | output and exit code |
| `Coder::IntegrationService#test` | `check_health` | the integration's own result |

Rules:

- The adapter reaches them through **one seam class**, `Adapters::Coder::Workspaces.new(integration:)`, built from the runner's `integration`, and passed to the adapter as a dependency (a test passes a recording one, as `Coder::HealthCheck` is passed `SshRunner` today). It holds no state between calls.
- The Coder services raise their own errors and know nothing of `Runners::Errors`. Mapping is the adapter's.
- The adapter does Coder IO **outside** `Environments.locked`, and saves each result under it, as `Provisioning` does.
- Lock rows of the integration (`integration_data`) are the integration's. The runner never writes them: it identifies the hold by `Holder.environment(id)`, which is the only coupling, by id.
- The hosted tools and `DeadWorkspaceReaper` do not call `Runners`.

## 11. The rework plan

### 11.1 Order of change in PR #920

PR #920 is rebased on `develop` after this design merges, and reworked in commits that each keep the suites green. A commit is a move or a mechanical change unless its row says otherwise.

| # | Commit | Proof |
|---|---|---|
| 1 | `Runners::Reasons` and `Runners::Errors`; `NoMachine`, the constants, `Pending`, `ProvisionError`, `UnsupportedOperation`, `Refused` renamed, callers updated (`AdmittedPhaseActivity`, `SessionAdmission`, `Resolver`, `RunnerRuntime`) | the whole runner suite, `admitted_phase_activity` tests |
| 2 | Directories: `git mv` into `use_cases/`, `adapters/`, `infrastructure/`, `ManualAdapter` → `Adapters::Manual`, `Machines` split (§4). No logic change; a separate commit so `git blame` and review follow the files | the suites, unchanged but for constants |
| 3 | `Infrastructure::Locks` and `Environments` (`locked`, `apply!`, `create!`, `free!`, `let_go!`); the four state-change places call `apply!`; ownership test added | `machines_test`, `runner_failed_machine_test`, `runner_session_launch_test`, `allocator_test`, the ownership test |
| 4 | Adapter interface: `ReleaseContext` replaces `runtime:`; `Operations.run!` and `Outcome` move down; `ContactLoss.lapsed?` and `GRACE` move to `Liveness`; `fail!`, `release!` and `end_registration!` become state-only and `teardown!` is added; `Adapters::Provisioned` replaces `Provisioning`; `FakeProvisionedAdapter` becomes its subclass | the same, plus the `Provisioned` step tests of 17c |
| 5 | Registration: `mint_unbound_registration!`/`mint_bound_registration!`, the three registration methods, `issue_registration!`, `check_in!`; `RegisterMachine`, `IssueRegistration`, `CheckIn`, `EndRegistration`; `rotate!` split into `rotate_pair!` and `RefreshCredentials` | the `register` conformance fixtures, `credentials_test`, the gateway tests |
| 6 | Use cases for the session path: `AcquireEnvironment`, `ReleaseEnvironment` (`ready?`, `stop_first?`, `call`), `SweepAbandoned`; `RunnerRuntime` and the activities call them; `Allocator` and `Machines` are deleted | `runner_runtime_test`, `runner_runtime_contract_test`, the sweep and cleanup activity tests |
| 7 | `RetireRunner` replaces `Revocation` and the `Runner` callbacks; `soft_delete!` removed | the runner Revoke tests for both types |
| 8 | `ListEnvironments`, `ConfigSchema.record_rules`; the remaining checks of §9 | model tests, controller tests |
| 9 | `layering_test.rb` and the ownership tests; `runtime-layers.md` updated (§11.4) | the new tests |

### 11.2 What the rework must not change

Guarantees 1 to 12 of `runtime-layers.md`, as this table shows by where each is held after the move:

| Guarantee | Held by after the rework |
|---|---|
| 1 start fails through one path | `AcquireEnvironment` raises `Errors::NoEnvironment`, `ProvisionError`; `RunnerRuntime#create_container` unchanged |
| 2 only capacity waits | `AcquireEnvironment`, `Adapters::Manual#wait_for_environment!`, `Errors::Pending` |
| 3, 4, 5, 6, 10 | not touched: the activity, `ContainerService`, `Sessions::Lifecycle`, `RunnerRuntime#exec` |
| 7 contact loss keeps the slot | `UseCases::ContactLoss`, `RunnerRuntime#cleanup_ready?` → `ReleaseEnvironment.ready?`, `Adapter#cleanup_waits_for_unheard?` |
| 8 one session per machine | `AcquireEnvironment`, `Environments`, the unique index; `Operations.enqueue!` |
| 9 freed only after a scrub or reset | `Adapters::Manual#release!` then `Environments.free!`; `SweepAbandoned` |
| 11 fails only for its own failure | `Adapter#fail!` callers: `CheckIn`, `RefreshCredentials`, `Manual#release!`, `settle_abandoned!` |
| 12 Revoke ends every environment through its adapter | `EndRegistration`, `RetireRunner` |

### 11.3 Two details that are not pure moves

1. **`teardown!` after the commit.** In #920 the test adapter's `fail!` and `release!` call `teardown` inside the same call that changes state. For `manual` there is no teardown, so nothing changes. For a provisioned type the state change commits first and the IO follows, so a crash between them leaves a `tearing_down` row, which the reconciler of 17d drives (runner-coder.md §11). 17c ships no provisioned type, so the window exists only in the test adapter's tests.
2. **`RefreshCredentials`.** The reuse path used to call `Allocator.fail!` from inside `Credentials.rotate!`'s transaction. It now calls the adapter's state-only `fail!` from the use case inside the same transaction: the revocation and the failure still commit together.

### 11.4 What `runtime-layers.md` says after 17c

The 17c rework replaces the layer diagram and the layer table of that document with §3 of this one (the `RunnerRuntime` row names the use cases it calls), replaces "Where differences between types live" with the adapter's methods of §5.2 and the rule of the call direction, changes `Machines`/`Allocator` to the new names in guarantees 1, 2, 5, 7 to 9, 11 and 12, and rewrites "Adding a runtime or a runner type": a new type adds `adapters/<type>.rb` (or a subclass of `Adapters::Provisioned`), one `REGISTRY` entry, and a row in `ConfigSchema.record_rules`; it calls no use case and no layer above; nothing outside `adapters/` names it. 17d updates it again for the `coder` guarantees, as runner-coder.md §14 says.

### 11.5 Tests that prove it

- **The suites that must pass unchanged in behaviour:** `machines_test` (as `adapters/manual/availability_test` and the use-case tests), `runner_session_launch_test`, `runner_failed_machine_test`, `machines_concurrency_test` (as `acquire_environment_concurrency_test`), the `register` conformance fixtures (`runner_protocol_conformance_test`), `runner_runtime_test`, `runner_runtime_contract_test`, `credentials_test`, `runner_gateway_*` tests, the cleanup and sweep activity tests, the model and state-machine tests of 17c. Only constants and class names change in them.
- **`test/services/runners/layering_test.rb` (new).** Reads the source of each directory and fails when: a file under `infrastructure/` references `UseCases::` or `Adapters::` or `Adapter.for`; a file under `adapters/` references `UseCases::`, `RunnerRuntime`, `ContainerRuntime::RunnerRuntime` or `ContainerRuntime.for_session`; a file under `use_cases/` references another `UseCases::` constant; a file outside `adapters/` and the allowlist of §9 matches `runner_type|manual\?|coder\?|origin_(allocated|registered)`. The allowlist is a literal list in the test, each entry with the reason of §9.
- **`runner_environment_ownership_test.rb` (new)** for the state events (§6.2), and **`runner_ownership_test.rb` (new)** for the runner's `revoke` (§8.2).
- **`adapter_contract_test.rb` (new).** For `Adapters::Manual` and the test adapter: every method of §5.2 is implemented (none raises `NotImplementedError`), each state-changing method runs inside an outer transaction without IO (a recording double for the Coder seam asserts no call), and each is idempotent when called twice.
- **Lock order.** The revoke-vs-acquire test of 17c stays, and a test that `Locks` functions are the only callers of `Runner.lock` in `app/services/runners`.
- **A manual runner's token cannot reach a bound registration, and the reverse:** one test per adapter on `issue_registration!`, `lock_registration_target!` and `register_machine!`, including the refusal of another runner's environment, a `gone` row and a wrong state.

### 11.6 What 17d builds on

17d (runner-coder.md §14) adds `Adapters::Coder < Adapters::Provisioned` and `Adapters::Coder::Workspaces` (§10), implements the hooks of §5.5, registers `coder`, and adds the reconciler as a use case (`UseCases::ReconcileEnvironments`) that calls `Adapter#teardown!` and `Adapter#fail!`. 17d does not touch a use case, the `Environments` module, `RunnerRuntime`, or the activities, and its layering test run is the first check of a reviewer.

## 12. Edits made to `runner-coder.md`

§5 (the allocator is now three use cases and an infrastructure module), §6.1 (`end_registration!` is state-only with `teardown!`), §7.4 (the adapter methods, now the interface of §5.2 here), §8.1 and §8.4 (the two mint functions and the registration methods), and the 17c and 17d rows of §14 now point to this document for names and layout. The behaviour those sections describe does not change.

## 13. Edge cases and risks

- **A broad rename.** The rework touches every file of `app/services/runners`, `RunnerRuntime`, three activities, five controllers and the tests. Commit 2 is moves only and is reviewed as such. The old constants (`Runners::ManualAdapter`, `Runners::Machines`, `Runners::Allocator`) are removed, not aliased, so a stale reference fails loudly; `Resolver::Refused` and `Resolver::REASONS` are the two aliases kept (§7) because they are public to non-runner code.
- **`FOR UPDATE` on the runner row for `manual`.** As runner-coder.md §15 already states; `Locks.runner_for_update!` keeps it. No change from #920.
- **The layering test is a source scan,** so it can be fooled by metaprogramming and fail on a comment. It strips comments before matching, and the allowlist is the one place a legitimate exception is recorded. It is a guard against the drift this task found, not a proof.
- **`Adapters::Provisioned` is an inheritance base for one real type.** It exists because 17c must exercise the arm before Coder, and `kubernetes` (DESIGN.md) is the second provisioned type. If `coder` and `kubernetes` diverge in the steps, the template method is the thing to split, not a reason to move code back up.
- **State-only methods inside a caller's transaction.** An adapter that does IO in `fail!` would hold the credential-reuse transaction's locks across a network call. The contract test (§11.5) catches it for the test adapter and the Coder seam's recording double catches it for 17d.
- **A caller that skips the use case** (a console script calling `Environments.apply!` directly) is allowed by Ruby. The ownership tests cover the state events and the runner's `revoke`; nothing covers `Environments.free!`. It is named, not prevented.
- **The `ReleaseContext` carries a deadline computed from the Temporal activity.** It is built in `RunnerRuntime`, the one place that reads the activity context, so no adapter touches Temporal.
- **Refusal order for `IssueRegistration`** (§9) differs for a type that does not exist yet.

## 14. Decisions and assumptions

| # | Decision | Source |
|---|---|---|
| D1 | Four layers, one-way calls, adapters below use cases | The task's hierarchy |
| D2 | A use case is a `module_function` module with named parameters, one per verb, in `use_cases/` | implementation-patterns "A service takes named parameters"; `Runners::Registration` and `Operations` today |
| D3 | Adapters are classes under `adapters/<type>`; the base class and registry stay `Runners::Adapter` | The task's "one directory per type"; `Adapter.for` has many callers |
| D4 | State events are fired only by `Infrastructure::Environments.apply!`, enforced by a test | The task; `Sessions::Lifecycle` and its ownership test as the model |
| D5 | State-changing adapter methods are state-only; IO is `teardown!`, after the commit | Needed so `fail!` can run inside `RefreshCredentials`' transaction without IO under a lock; runner-coder.md §5.2 "IO outside the lock" |
| D6 | `ReleaseContext` (values and callables) replaces `runtime:` | The task: "the adapter calls the runtime, a layer above it" |
| D7 | `Runner` revoke and delete become `UseCases::RetireRunner`, the model callbacks go | The task, item 6 |
| D8 | Per-type record rules (`reuse_policy`, `max_environments`, `integration`) are data in `ConfigSchema`, not an adapter method | A `coder` runner must validate before the adapter is registered (17c has `coder` creatable only in tests); the patterns document allows a validation to call `ConfigSchema` |
| D9 | Registration is three adapter methods in the order of the locks, so the order runner → environment → credentials and the order of refusals do not change | runner-coder.md §6.1, §8.4; `Registration.register!` as built |
| D10 | `runtime-layers.md` is updated by the 17c rework, not by this pull request | It states that it describes the code as built; updating it before the code would make it false. §11.4 fixes its content. This is the one place the design departs from "Designs to update" in the task, and the reviewer should confirm it |
| D11 | A shared abstract `Adapters::Provisioned` | §5.5; the test adapter needs it in 17c |
| D12 | `Selection`, `Form`, `Save` keep their names as use cases | No behaviour reason to rename |

## 15. Deferred

- **The reconciler** of runner-coder.md §11 stays in 17d, now as `UseCases::ReconcileEnvironments`.
- **The Rebuild action** (17e) and its use case: the adapter method `rebuild!` exists; its caller is built with the page.
- **Unifying `Credentials::Refused` and `Errors::Refused`.** Two classes with the same shape and different mappings (gateway status table vs. the launch messages). Merging them changes the gateway's mapping and is not needed to remove a type check.
- **Splitting `RunnerRuntime`** (it is large). It stays an entry point that calls use cases; its size is not a layering problem.
- **A `kubernetes` adapter.** `Provisioned` is its base when it comes; nothing here designs it.
- **The UI.** `capabilities` and `listed_environments` are the interface it will read; no frontend change here.
- **Open questions: none.** Every decision above follows from the task, the repository, or the earlier design documents.
