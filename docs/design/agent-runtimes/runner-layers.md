# Runners: the layers and the adapter boundary

**Status:** proposed (task #308, round 2). Written against `origin/develop`, PR #920 (17c, task #305) at `57cd4565` and PR #919 (17b, task #304). Neither is merged. PR #920 will not be merged as it is: 17c is reworked to this design (§12), before this design merges, to try it on real code.
**Parent:** [`runner-coder.md`](runner-coder.md) §5, §6, §7.4, §8 and §14, which this document replaces where it says so (§13 lists the edits made there). Background: [`DESIGN.md`](DESIGN.md).
**Scope:** design only. No application code, no runner (Go) code, no UI, no new runner type, no Coder adapter code. `docs/architecture/runtime-layers.md` describes the code as built, so the 17c rework updates it (§12.4 gives the text); this pull request does not.

## 1. Overview

17c works and passed QA, but runner types leak out of the adapters and the layers cannot be seen in the code. The hierarchy wanted is:

```
entry point (controller, Temporal activity, schedule, RunnerRuntime)
  → a core module (one area, several methods)          Runners::Core::*
    → Adapter.for(runner)
      → the type's adapter method                       Runners::Adapters::*
        → infrastructure (store, credentials, ops, gateway, relay)   Runners::Infrastructure::*
```

**Adapters call only downward. No code outside an adapter decides by runner type.** This document fixes the layers (§3), the layout of `app/services/runners/` (§4), the complete adapter interface (§5), who owns locks and state changes (§6), what runs inside and outside a transaction and who does the IO (§7), where shared errors and constants live (§8), the entry points (§9), the type checks that remain and why (§10), the Coder services laid out by the same layers (§11) and the rework (§12).

**No behaviour change.** `manual` runners run in production for companies on `external_runners`. The `manual` suites (`machines_test`, `runner_session_launch_test`, `runner_failed_machine_test`), the `register` conformance fixtures and the guarantees 1 to 12 of `runtime-layers.md` hold. Every change below is a move of code, a rename, or a change in which class calls which. The behaviour-relevant details are named in §12.3 and §14.

### What PR #920 does today, in the terms of this design

| Problem found in #920 | Where | Fixed by |
|---|---|---|
| Type checks outside adapters: `manual?`, `coder?`, `origin_allocated?` | `Credentials.mint_registration!`, `MachineRegistration`, `RunnerMachinesList`, `Registration.lock_bound_environment!`, `Credentials.lock_bindable_environment!`, the `Runner` model | §5.3, §10 |
| An optional mode parameter picks a behaviour | `mint_registration!(…, environment: nil)` | two functions, one per behaviour (§5.3) |
| Generic code uses the `manual` helper `Machines` | `Allocator`, `Resolver`, `AdmittedPhaseActivity` | `Runners::Reasons` and `Runners::Errors` (§8) |
| Calls go upward | adapters call `Allocator.transition!`/`free!`; `ManualAdapter` calls the runtime it is passed and `ContactLoss.lapsed?`; `Provisioning` ↔ adapter; `Credentials.rotate!` calls `Allocator.fail!` | §3, §5, §6 |
| Four places change an environment's state | `Allocator.transition!`, `Registration.fill_environment!`, `CheckIn.arrive!`, the adapters' `end_registration!` | one owner, `Infrastructure::Store::Environments.apply!` (§6) |
| A hidden entry point | `Runner` `after_save` callbacks call `Revocation.end_sessions!` | `Core::Registration.revoke_runner!` and `.delete_runner!` (§9.2) |
| Hidden after-commit work | `Operations.enqueue!` wakes the runner, `RelaySignals` publishes, `RunnerEnvironment` `after_save` signals the relay, all through `after_all_transactions_commit` or a callback | the caller runs each step itself (§7) |
| 33 (46 with 17c) files at one level | `app/services/runners/` | §4 |

## 2. Approach, and the alternatives considered

**Chosen: four layers with a one-way rule; a few modules of several methods each in the second layer, grouped by area; adapters as classes under `adapters/<type>`; infrastructure in subdirectories by area that knows nothing of adapters; one owner of every environment state change; every IO step run explicitly by the method that ran the transaction.**

| Alternative | Rejected because |
|---|---|
| Keep `Runners::Allocator` as the one service and only move the type checks into adapter methods | Leaves the cycles of #920 (`Allocator` ↔ adapter, `Provisioning` ↔ adapter, runtime ← adapter). The layers would still not be visible in the code |
| Adapters receive a context object that exposes the allocator (`adapter.release!(env, session, allocator:)`) | The same upward call, passed as an argument. `ManualAdapter#release!(runtime:)` is exactly this |
| One class or module per verb (round 1: `UseCases::AcquireEnvironment`, `ReleaseEnvironment` …) | Fourteen files of one method each. The reader sees verbs, not areas. Grouping is the codebase's habit: `Registration`, `Operations`, `Credentials` are modules of several `module_function` methods with named parameters (implementation-patterns "A service takes named parameters") |
| One class per use case with `#call` and instance state | Same reason, and the runner services keep no instance state |
| A `Runners::Adapters::Base` with every method defaulted | A default hides a type that forgot a method. Each method is implemented per type, and the interface raises `NotImplementedError` |
| Keep the `Runner` `after_save` callbacks and the `after_all_transactions_commit` calls | They are entry points and IO steps that no caller can see (§7, §9.2) |

## 3. The layers

```
 L1  Entry points      controllers · Temporal activities and workflows · schedules · ContainerRuntime::RunnerRuntime
      │ call
 L2  Core              Runners::Core::*            4 modules by area; owns the transaction, the lock order, the generic decision, and the IO step after the commit
      │ call
 L3  Adapters          Runners::Adapters::*        what is specific to one runner type; one directory per type
      │ call
 L4  Infrastructure    Runners::Infrastructure::*  store and locks · credentials · op queue · gateway helpers · relay and tunnel helpers
      │
     Models, state machines (RunnerEnvironment, RunnerEnvironmentStateMachine, Runner, TerminalSession …)
```

**The name of L2 is `Core`** (decision D13). The round-1 name `UseCases` exists nowhere else in `app/`, so it would be a new word for the reader. `runtime-layers.md` and the task already say "the core" for `Allocator`, `Provisioning` and `Operations`, so `Runners::Core` is the word the project uses. `Services` would repeat the directory (`app/services/runners/services`), and `Operations`, `Lifecycle`, `Manager` are taken or say nothing.

| Layer | Decides | Does not decide |
|---|---|---|
| L1 entry point | Turns a request, an activity input or a session into named parameters; maps a named error to a status or to a Temporal error; on the session path, how a container call is carried out (`RunnerRuntime`) | Anything about an environment's state, a hold, a credential or a runner's status: it calls a core module |
| L2 core | What is generic to every type: the order of locks, the retired-runner refusal, the `max_environments` count, the idempotence of a retried acquire, the capacity wait, the grace of contact loss, which refusals a registration raises, and the order "transaction, then IO step, then signals". It calls `Adapter.for(runner)` and then the adapter's method | Anything that depends on the type. It never reads `runner_type`, `origin`, a capability or a policy |
| L3 adapter | What the type does: how an environment comes into being, how it is made ready, what happens to it after a session, when it fails, how it ends, how its health is read | A lock order, a hold, a count, a session's state, a transaction around several environments |
| L4 infrastructure | Mechanism with no type: `Store::Environments` takes the environment's row lock and is the only code that fires `RunnerEnvironmentStateMachine` events; `Store::Locks` takes the runner's; `Credentials` mints, issues and revokes; `Operations` queues and awaits | Which type is calling. It never references `Core` or `Adapters` |

**The call rule.** A layer calls the layers below it and nothing above. Specifically:

1. L3 calls L4, the models, and other domain services outside `Runners` (`Sessions::Lifecycle.fail_if`, and `Coder::Core::*` through its seam, §11.4). It never calls L2, and it never takes the runtime as an argument.
2. L4 calls only models and other L4 modules. It raises named errors; it never calls an adapter.
3. L2 calls L3 through `Adapter.for(runner)` and L4. **A core module does not call another core module.** What two modules share goes down to L4 (for example the check that a runner is not retired, `Store::RunnerStatus.check!`). Calls inside one module are fine.
4. L1 calls L2. It may also call L4 modules that change no environment, no hold and no credential: the op queue's reads, the gateway helpers (`ResultUploads`, `Proxy`, `Version`, `ProtocolSchema`, `Liveness`, `Release`, `InstallScript`), the relay helpers (`Route`, `Tunnel*`, `Checks`), and read the models and their scopes (`RunnerEnvironment.held_by(session)`). Anything that changes an environment, a hold, a credential or a runner's status goes through L2.
5. What an adapter needs from the layer above arrives as **a value or a callable the entry point owns**, never as the object: the release gets `ReleaseContext` (a deadline, a scrub image, an `on_wait` callable) in place of `runtime:` (§5.4).
6. **No hidden hooks** (§7): no code in `Runners` or in the runner models schedules work with `after_commit`, `after_save` that does IO, or `ActiveRecord.after_all_transactions_commit`.

`test/services/runners/layering_test.rb` (§12.5) enforces rules 1, 2, 3 and 6 by reading the source, so a violation fails CI.

### 3.1 The call graph per entry point

Each line is an entry point of the table in the task. `→` is a call; `⇢` is an injected value or callable. `(tx)` is a transaction the core module opens; `(after)` is a step it runs after that transaction has returned, as its next statement (§7).

```
Machine registration     RegistrationsController#create
                         → Core::Registration.register!
                           (tx) → Store::Locks.live_runner_shared!
                                → Adapter#lock_registration_target!    (env row lock; second in the order)
                                → Credentials (lock the token; third)
                                → Adapter#register_machine!            (creates the row, or fills the platform's row)
                                  → Store::Environments.create! | .apply!
                                → Credentials::Tokens.issue_pair!, Gateway::Liveness.record!
                           (after) → Relay::Signals

Token minting (operator) RunnerRegistrationTokens#render_registration_token
                         → Core::Registration.issue_token! → (tx) Adapter#issue_registration! → Credentials::Tokens.mint_unbound_registration!
Token minting (platform) Adapter#inject_bootstrap (inside Adapter#advance!) → Credentials::Tokens.mint_bound_registration!

Check-in                 CheckInsController#create
                         → Core::Registration.check_in!
                           (tx) → Store::Environments.locked → Adapter#fail! | Adapter#check_in!
                           (after) → Adapter#teardown!, Relay::Signals

Credential refresh       TokensController#create
                         → Core::Registration.refresh!
                           (tx) → Credentials::Rotation.rotate_pair!   → on reuse: Adapter#fail!
                           (after) → Adapter#teardown!, Relay::Signals

Runner revoke / delete   RunnersController#revoke | #destroy
                         → Core::Registration.revoke_runner! | .delete_runner!
                           (tx) → Runner revoke event, Credentials::Revocation.revoke_all!, deleted_at
                           (after) → per environment: Store::Environments.let_go!, Sessions::Lifecycle.fail_if,
                                       Adapter#end_registration!, Adapter#teardown!, Relay::Signals
                         schedule → Core::Registration.finish_pending_retirements!   (the crash recovery of the above, §7.4)

Machine revoke / unregister
                         MachinesController#revoke | RegistrationsController#destroy
                         → Core::Registration.end_registration!
                           (tx) → Adapter#end_registration!    (after) → Adapter#teardown!, Relay::Signals

Session start            RunnerRuntime#create_container
                         → Core::Allocation.acquire!
                           (tx) → Store::Locks.runner_for_update! → Store::Environments (take / create!) → Adapter#new_environment | #wait_for_environment!
                           (after, no lock) → Adapter#advance!   → provision | prepare | inject_bootstrap (provisioned types), Relay::Signals

Session end              RunnerRuntime#cleanup_ready? | #cleanup_session
                         → Core::Allocation.cleanup_ready? | .stop_first? | .release!
                           (no tx) → Adapter#cleanup_waits_for_unheard? | Adapter#release!(environment, session, ReleaseContext ⇢)
                                     → Operations::Run.call → Store::Environments.free! | Adapter#fail!
                           (after) → Adapter#teardown!, Relay::Signals

Abandoned sessions       SettleAbandonedActivity → Core::Allocation.sweep_abandoned! → Adapter#settle_abandoned!   (after) → Operations::Queue.wake, Adapter#teardown!
Contact loss             ScanDeadContainersActivity → Core::Allocation.scan_contact! → Adapter#observe → Sessions::Lifecycle.fail_if → Store::Environments.let_go! (retired runner)
Launch check             SessionService, WorkflowService → Core::Selection.resolve → Adapter#launch_refusal
Health                   RunnerHealth::CheckActivity → Core::Management.check_health! → Adapter#check_health
Runner form, save        controllers → Core::Management.form, .save! → Adapter#capabilities, ConfigSchema
Machines list            RunnerMachinesList → Core::Management.list_environments → Adapter#listed_environments, #machine_counts
```

Before and after, for the two paths of the task that made cycles:

```
today   RunnerRuntime → Allocator.acquire! → Adapter#advance! → Provisioning.advance! → adapter.provision … → Allocator.transition!
                        RunnerRuntime#cleanup_session → Allocator.release! → ManualAdapter#release!(runtime:) → runtime.lifecycle_op → Operations → Allocator.free!
target  RunnerRuntime → Core::Allocation.acquire! → Adapter#advance! (Provisioned: the step machine, itself) → Store::Environments
                        RunnerRuntime → Core::Allocation.release! → Adapter#release!(…, ReleaseContext) → Operations::Run, Store::Environments
```

## 4. The layout of `app/services/runners/`

Directories are Zeitwerk namespaces. Class names follow the path. A move is a `git mv` plus a constant rename, with no logic change (§12.2). A reader sees the layers from the first level of the tree and the areas from the second.

```
app/services/runners/
  adapter.rb                         Runners::Adapter        the interface, Adapter.for / for_type / available_types, REGISTRY, Health, Refusal, ReleaseContext
  capabilities.rb                    Runners::Capabilities   what an adapter answers for `capabilities` (data)
  reasons.rb                         Runners::Reasons        wait and refusal reasons shared by every type (§8)
  errors.rb                          Runners::Errors         NoEnvironment, Pending, ProvisionError, UnsupportedOperation, Refused, InTransaction, InvalidTransition (§8)

  core/                              L2: four modules, one per area
    allocation.rb                    Core::Allocation     acquire!, release!, cleanup_ready?, stop_first?, sweep_abandoned!, scan_contact!
    registration.rb                  Core::Registration   issue_token!, register!, check_in!, refresh!, end_registration!, revoke_runner!, delete_runner!, finish_pending_retirements!
    selection.rb                     Core::Selection      resolve, select (launch check and the choice of a runner)
    management.rb                    Core::Management     form, save!, check_health!, list_environments

  adapters/                          L3, one directory per type
    manual.rb                        Adapters::Manual                    was ManualAdapter
    manual/availability.rb           Adapters::Manual::Availability      was Machines (availability, unavailable_message)
    provisioned.rb                   Adapters::Provisioned               abstract base of the platform-made types; was Provisioning (§5.5)
    coder.rb, coder/workspaces.rb    17d. Adapters::Coder < Provisioned, and the seam to the Coder services (§11.4)

  infrastructure/                    L4, one directory per area
    store/                           the environment's row, the runner's lock, the runner's status
      environments.rb                Store::Environments    the one owner of an environment's row, hold and state events (§6)
      locks.rb                       Store::Locks           the runner row's locks, and the lock order in one place
      runner_status.rb               Store::RunnerStatus    was Resolver.check_status!
    credentials/                     was credentials.rb (248 lines), split by what it does
      tokens.rb                      Credentials::Tokens    mint_unbound_registration!, mint_bound_registration!, issue_pair!, usable, refreshable, record_use!
      rotation.rb                    Credentials::Rotation  rotate_pair!, retry?
      revocation.rb                  Credentials::Revocation  revoke_all!, revoke_family!, revoke!
      refused.rb                     Credentials::Refused   stays, the gateway maps it to a status
    operations/                      the op queue (was operations.rb, 304 lines)
      queue.rb                       Operations::Queue      enqueue!, wake, claim, complete, expire
      run.rb                         Operations::Run        call: enqueue, wake, await, return an Outcome
      outcome.rb                     Operations::Outcome    was RunnerRuntime::Outcome; failure_text
    gateway/                         what the runner's HTTPS protocol needs
      protocol_schema.rb             Gateway::ProtocolSchema
      version.rb                     Gateway::Version
      release.rb                     Gateway::Release       the runner release pins (not a session's release)
      result_uploads.rb              Gateway::ResultUploads
      install_script.rb              Gateway::InstallScript was machine_install_script.rb
      proxy.rb                       Gateway::Proxy         the callback proxy
      liveness.rb                    Gateway::Liveness      also `lapsed?` and `GRACE`, from ContactLoss
    relay/                           the relay and the tunnel
      signals.rb                     Relay::Signals         was relay_signals.rb; publishes, defers nothing (§7)
      route.rb, checks.rb            was relay_route.rb, relay_checks.rb
      tunnel.rb, tunnel_ticket.rb    Relay::Tunnel, Relay::TunnelTicket
    config_schema.rb                 Infrastructure::ConfigSchema   per-type data and pure functions; models read it (§10)
```

The three lock- or state-owning files are the only ones the ownership tests (§6, §12.5) name; the other areas can be reorganised without touching a rule.

**Every file of PR #920 has a home:**

| #920 file | Home |
|---|---|
| `adapter.rb`, `capabilities.rb` | stay at the top: the interface and its data |
| `provision_error.rb`, `unsupported_operation.rb` | `errors.rb` |
| `machines.rb` | split: `NoMachine` → `Errors::NoEnvironment`; `UNREACHABLE`, `RUNNER_CAPACITY` → `reasons.rb`; `availability`, `unavailable_message` → `adapters/manual/availability.rb`; `label` → `RunnerEnvironment#label`; `failure_text` → `operations/outcome.rb` |
| `manual_adapter.rb` | `adapters/manual.rb` |
| `provisioning.rb` | `adapters/provisioned.rb` (the step machine becomes the base class's `advance!`) |
| `allocator.rb` | `core/allocation.rb` (`acquire!`, `release!`, `sweep_abandoned!`); `transition!`, `free!`, `let_go!`, `held_by` → `infrastructure/store/environments.rb` |
| `registration.rb` | `core/registration.rb` (`register!`, `end_registration!`); row creation and filling → `Adapters::Manual#register_machine!`, `Adapters::Provisioned#register_machine!` |
| `machine_registration.rb` | `core/registration.rb` (`issue_token!`) |
| `check_in.rb`, `revocation.rb` | `core/registration.rb` (`check_in!`; `revoke_runner!`, `delete_runner!`) |
| `contact_loss.rb` | `core/allocation.rb` (`scan_contact!`); `lapsed?`, `GRACE` → `gateway/liveness.rb` |
| `resolver.rb`, `selection.rb` | `core/selection.rb`; the status check → `store/runner_status.rb` |
| `form.rb`, `save.rb`, `health_check.rb`; the machine list of `RunnerMachinesList` and `Runner#machine_counts` | `core/management.rb` |
| `credentials.rb` | `infrastructure/credentials/` (`rotate!` splits, §5.3) |
| `operations.rb` | `infrastructure/operations/` |
| `result_uploads.rb`, `liveness.rb`, `release.rb`, `version.rb`, `protocol_schema.rb`, `proxy.rb`, `machine_install_script.rb` | `infrastructure/gateway/` |
| `relay_signals.rb`, `relay_route.rb`, `relay_checks.rb`, `tunnel.rb`, `tunnel_ticket.rb` | `infrastructure/relay/` |
| `config_schema.rb` | `infrastructure/config_schema.rb` |

Tests mirror the layout: `test/services/runners/core/`, `adapters/`, `infrastructure/<area>/`, with the existing files moved and renamed (`machines_test.rb` → `adapters/manual/availability_test.rb` plus the `core/allocation_test.rb` cases that cover its acquire paths; the suites named in §1 keep their names and paths).

## 5. The adapter interface, complete

`Runners::Adapter` declares every method and raises `NotImplementedError`. Each is implemented per type, and a type that cannot do something answers so (`Manual#new_environment` is `nil`); only an action with no meaning for the type raises `Errors::UnsupportedOperation` (Rebuild on `manual`). Whether a method runs inside or outside a transaction, and what IO it does, is set **per method** in §7.2, not per type.

### 5.1 The registry

`Adapter.for(runner)` and `Adapter.for_type(type)` are the one place that maps a type to a class. `REGISTRY` holds `"manual" => "Runners::Adapters::Manual"`; 17d adds `coder`. A type without an entry raises `Adapter::UnavailableType`.

### 5.2 The methods, and who calls each

| Method | Purpose | Called by |
|---|---|---|
| `capabilities(runner)` | `Capabilities` (provisionable, rebuildable) | `Management.form`, `.save!` |
| `check_health(runner, now:)` | `Health(status, reason)`, no outbound call for `manual` | `Management.check_health!` |
| `observe(environment, now:)` | `:running`, `:unknown`, `:missing` | `Allocation.scan_contact!` |
| `launch_refusal(runner, pick_from:)` | `nil` or `Refusal(reason, message)` | `Selection.resolve` |
| `listed_environments(runner)` | the rows the runner page lists (`manual`: all; others: the Environments section of 17e) | `Management.list_environments` |
| `machine_counts(runner)` | `{ busy:, total: }` or `nil` | `Management.list_environments` |
| `issue_registration!(runner, created_by:)` | the token an operator installs a machine with. `manual` mints one unbound; a type whose environments the platform makes raises `UnsupportedOperation` ("Only a manual runner registers machines.") | `Registration.issue_token!` |
| `lock_registration_target!(credential)` | locks the row the token is bound to and checks it may be filled; `nil` for a type whose machines register themselves. Raises `Credentials::Refused("invalid_token")` | `Registration.register!` |
| `register_machine!(credential, target, attributes)` | `manual`: creates the row. Provisioned: fills `target`. Returns the environment; raises `Credentials::Refused("invalid_registration")` | `Registration.register!` |
| `check_in!(environment)` | the machine reported in and its preflight passed. `manual`: nothing (a registered machine is in service). Provisioned: `check_in` event (`booting → idle`) | `Registration.check_in!` |
| `end_registration!(environment, ended_by:)` | credentials revoked, a live session failed with the message that names the machine, the row leaves service. `manual`: `unregister`. Provisioned: `begin_teardown`. State only | `Registration.end_registration!`, `.revoke_runner!`, `.delete_runner!`, `.finish_pending_retirements!` |
| `new_environment(runner)` | attributes of a row the platform makes for a session, or `nil` | `Allocation.acquire!` |
| `wait_for_environment!(runner, session)` | when none is free and none can be made: raises `CapacityError` (a wait) or `Errors::NoEnvironment` | `Allocation.acquire!` |
| `advance!(environment)` | one step toward ready: `:ready` or `:pending`, or raises `ProvisionError` or `CapacityError` | `Allocation.acquire!` (outside the runner lock) |
| `cleanup_waits_for_unheard?(environment)` | whether a cleanup waits for an environment that is not heard | `Allocation.cleanup_ready?`, `.stop_first?` |
| `release!(environment, session, context)` | the session is done with the environment. `manual`: scrub or reset (ops sent and awaited), then free, or fail. Provisioned: `begin_teardown`. Does not count the session's outcome | `Allocation.release!` |
| `fail!(environment, reason, holder: nil)` | the environment itself failed. `manual`: `mark_failed`. Provisioned: `mark_failed`, `begin_teardown`. With a `holder`, only while that session still holds it. State only | `Registration.check_in!`, `.refresh!`, and the adapter's own `release!` and `settle_abandoned!` |
| `teardown!(environment)` | **the IO of leaving service**, after the state change committed. `manual`: nothing. Coder (17d): `Coder::Core::Allocator#delete(holder:)`, `finish_teardown` on `:gone`. Idempotent | every core method that called `fail!`, `release!` or `end_registration!`, and 17d's reconciler |
| `rebuild!(environment)` | replace a failed environment. `manual`: raises `UnsupportedOperation`. Provisioned: `begin_teardown` | the Rebuild action (17e) through a core method |
| `settle_abandoned!(environment_id)` | one environment held by a session whose cleanup will never run: `:released`, `:failed`, `:reset_sent` or `:untouched`. Never waits for an op | `Allocation.sweep_abandoned!` |

The registration trio replaces `Registration.register!`'s branch on whether the token is bound to a row. `Core::Registration.register!` asks the adapter, in the order of the locks, and has no `if`.

### 5.3 Token minting and registration, with no type check and no mode parameter

`Credentials.mint_registration!(runner, created_by:, environment: nil)` had two behaviours chosen by an optional argument and checked with `manual?` and `coder?`, and was called from two layers. It becomes two functions of L4, each with one behaviour and no check of the type:

```ruby
Credentials::Tokens.mint_unbound_registration!(runner, created_by:)   # one machine per use; runner locked, live
Credentials::Tokens.mint_bound_registration!(environment)             # the environment's own token, once
```

`mint_bound_registration!` checks what the row is, not what the runner is: the environment belongs to the runner, is `provisioning`, and has no registration credential yet (`ArgumentError` otherwise, as today). The `origin_allocated?` check goes: the states of the two arms never mix (a `manual` row is `registered`, never `provisioning`), so the state is the whole condition. Only an adapter calls them: `Adapters::Manual#issue_registration!` calls the first, and the `inject_bootstrap` of a provisioned type calls the second. A runner of the wrong type for a caller cannot reach the wrong function, because the callers are the adapter methods.

`Credentials.rotate!` mixed a primitive (rotate the pair, detect reuse) with a decision (fail the environment). It splits: `Credentials::Rotation.rotate_pair!(credential)` returns `:rotated`, `:reuse_detected` or `:refused` and revokes the family, all under the runner → environment → credential locks it takes; `Core::Registration.refresh!` calls it, then `Adapter#fail!(environment, REUSE_DETECTED)` on reuse inside the same transaction, then `teardown!` after the commit, and raises `Credentials::Refused`. For `manual` the order of effects is the same as today: the revocation and the `failed` state commit together, because `fail!` is state-only (`refresh!` opens the transaction and `rotate_pair!` joins it).

### 5.4 `ReleaseContext`, in place of `runtime:`

```ruby
Adapter::ReleaseContext = Data.define(:failed, :scrub_image, :deadline_at, :on_wait)
```

`RunnerRuntime#cleanup_session` builds it from what it already knows: `failed`, `scrub_image(session)`, the lifecycle deadline (`deadline_at(nil, true)`, which reads the Temporal activity), and `method(:on_wait)` (heartbeat and cancellation). `Adapters::Manual#release!` runs its ops with `Operations::Run.call(environment, session, op:, payload:, deadline_at:, on_wait:)`, which is `Queue.enqueue!` plus the wake plus the await plus an `Outcome` (the class moves from `RunnerRuntime::Outcome` to `Operations::Outcome`; `RunnerRuntime#call` uses it too). Nothing in an adapter references a runtime.

### 5.5 `Adapters::Provisioned`, the base of the platform-made types

`Provisioning.advance!(environment, adapter)` called `adapter.provision`, which called `Provisioning.record_external_id!`, which is a cycle between a service and an adapter. It becomes an abstract class, `Adapters::Provisioned < Adapter`, whose `advance!` is the step machine of runner-coder.md §5.2 unchanged (one step per call, decided by the state, each idempotent, the clock of `Settings.runners.bootstrap_timeout` from the first `external_id`). It is a template method: the hooks are the subclass's.

| `Provisioned` implements | The subclass supplies |
|---|---|
| `advance!`, `check_in!`, `lock_registration_target!`, `register_machine!` (§8.4 of runner-coder.md), `release!`, `fail!`, `end_registration!`, `cleanup_waits_for_unheard?` (`false`), `rebuild!`, `record_external_id!` | `provision(env)`, `prepare(env)`, `inject_bootstrap(env)`, `teardown!(env)`, `new_environment`, `wait_for_environment!` (the default is the generic capacity wait), `capabilities`, `check_health`, `observe`, `launch_refusal`, `issue_registration!` (raises), `listed_environments`, `machine_counts` |

Inheritance is inside one layer: the base and the subclass are one object, and both call L4 only. `Adapters::Manual` does not inherit from it, because its arm shares nothing with the platform-made one. The test adapter of 17c, `FakeProvisionedAdapter`, is a subclass of `Provisioned`, registered in the test only, so the base class and its state transitions are exercised before any Coder code exists.

## 6. Who owns locks and state changes

### 6.1 The lock order, in one place

The order stays **runner → environment → credentials**. `Store::Locks` is the only code that locks a runner row and documents the order:

| Function | Lock | Used by |
|---|---|---|
| `Locks.runner_for_update!(id)` | the runner `FOR UPDATE` (serial count of `acquire!`) | `Allocation.acquire!` |
| `Locks.live_runner_shared!(id)` | `FOR SHARE`, refuses a retired runner (`runner_revoked`) | `Registration.register!`, the credential issuers |
| `Locks.runner_shared!(id)` | `FOR SHARE`, accepts a retired runner (the teardown lock path of runner-coder.md §6.1) | `Environments.locked_under_runner` |

These replace `Credentials.lock_runner!`, `lock_live_runner!` and the `FOR UPDATE` in `Allocator`. Two functions with optional modes would repeat the mistake of §5.3, so there are three.

### 6.2 `Store::Environments`

The adapters changed an environment through `Allocator.transition!`, which was above them. The mechanism moves down, to a module that no layer above is part of:

```ruby
Environments.locked(environment, holder: nil) { |locked| … }       # row lock, re-read, and with a holder only while that session holds it. nil when gone or lost
Environments.locked_under_runner(environment) { |locked| … }       # Locks.runner_shared!, then the row. For ending a registration
Environments.apply!(environment, *events, reason: nil, holder: nil) # the only code that fires the state machine's events
Environments.create!(runner:, attributes:, holder: nil)            # the only insert of a row
Environments.free!(environment, session)                           # the hold goes; the environment stays in service
Environments.let_go!(session)                                      # the hold goes for a retired runner's session
```

**`apply!` is strict.** It takes the row lock (re-reading under `locked`, so a caller already inside `locked` joins it), joins or opens a transaction, and fires `finish_build`, `check_in`, `begin_teardown`, `finish_teardown`, `mark_failed` and `unregister` in the order given. **An event that the current state does not allow raises `Errors::InvalidTransition`** (it names the environment, the event and the state), and the transaction rolls back, so an order of several events never half-applies. It does not skip an event whose `may_<event>?` is false.

A caller that tolerates a repeat checks first, **inside `locked`**, so the check and the event are under one lock:

```ruby
Environments.locked(environment) do |locked|
  Environments.apply!(locked, :check_in) if locked.may_check_in?   # a check-in that arrives twice is not an error
end
```

The callers that tolerate a repeat, and only these: the check-in of a machine that is already `idle` (`may_check_in?`), `fail!` of a row that already failed or left service (`may_mark_failed?`), `end_registration!` of a row already `gone` (`may_unregister?`, `may_begin_teardown?`), and `register_machine!` of a provisioned row (`may_finish_build?`; when false it is the `invalid_registration` refusal, as today). Every other call is a bug if the state does not allow it, and now fails loudly.

It saves the row (the model's callbacks write columns only, §7.3), and returns the locked row. It replaces the four places of #920:

| Place in #920 | After |
|---|---|
| `Allocator.transition!` (adapters, `Provisioning`) | `Environments.apply!` |
| `Registration.fill_environment!` (`finish_build`) | `Adapters::Provisioned#register_machine!` calls `apply!(target, :finish_build)` after the `may_finish_build?` check; it re-reads under the lock, so the register race of runner-coder.md §8.4 is unchanged |
| `CheckIn.arrive!` (`check_in`) | `Adapter#check_in!` → `apply!(environment, :check_in)` after the `may_check_in?` check |
| the adapters' `end_registration!` | `apply!(environment, :unregister, reason: ended_by)` (`manual`) or `apply!(environment, :begin_teardown, reason: ended_by)` |

`test/state_machines/runner_environment_ownership_test.rb` fails when an event of `RunnerEnvironmentStateMachine` (`finish_build!`, `check_in!`, `begin_teardown!` and the rest, with or without the bang) appears outside `infrastructure/store/environments.rb`, as `lifecycle_ownership_test.rb` does for sessions. The `may_<event>?` predicates are not events and are allowed anywhere. A direct write of `state` is already forbidden by the patterns document's anti-pattern. `RunnerEnvironment` attributes that are not state (a check-in's `os`, `arch`, `facts`, versions, `display_name`, `external_id`, `boot_started_at`) are written by the core method or the adapter that owns the step, under `locked`.

**An adapter takes the row lock without the allocator.** It calls `Environments.locked(environment, holder:)` or `apply!`, both of L4. `Allocator.transition!`'s caller contract is kept: the block does no IO.

### 6.3 What is the core's, what is the adapter's

- The core module holds the **transaction** that spans more than one environment or more than one table (the credential refresh, the register, the runner's retirement) and takes the **runner's** lock.
- The adapter holds the **environment's** lock through `Environments` and decides the **event**.
- A hold (`current_session_id`) is set by `Allocation.acquire!` (through `Environments.create!` and the `free`-scope take) and cleared by `Environments.free!`, `let_go!`, or by an event that clears it (`record_departure`, `record_teardown`, `record_failure` already do). An adapter never writes `current_session_id`.
- The session's state is `Sessions::Lifecycle`'s (guarantee 5). No L3 or L4 code fires a session event except through `Sessions::Lifecycle.fail_if`, as `end_registration!` does today.

## 7. Transactions and IO

This is the one place that says, for every method of the second and third layers, whether it runs inside or outside a transaction, whether it does IO, and who runs the IO. The rules are per method. A type does not change them.

### 7.1 The rules

1. **Two kinds of method.** An **in-tx** method may run inside its caller's transaction. It does database work only: no HTTP, no SSH, no op sent to a machine, no wait, no Redis publish. An **outside** method is called with no transaction open and opens a short transaction itself for each state change it makes, through `Store`. It may do IO between them. A method is one kind for every type: `Adapters::Manual#release!` sends ops and waits, so `release!` is *outside* for every type, including `Provisioned`, whose body is only a state change.
2. **The caller runs the IO step.** A core method that changes state and then needs IO is written as the transaction, then the IO as its next statements, in the same method body: `transaction { … }`, then `adapter.teardown!`, then the relay signals. No method schedules the IO for later. **None of `after_commit`, `after_save` that does IO, `after_rollback`, a state machine's `after_commit:`, or `ActiveRecord.after_all_transactions_commit` is used in `app/services/runners` or in `Runner`, `RunnerEnvironment`, `RunnerOperation`, `RunnerCredential`.** The layering test fails on them (§12.5).
3. **A core method that does IO refuses to run inside a transaction.** It starts with `Store::Transactions.none_open!`, which raises `Errors::InTransaction` when `connection.current_transaction.joinable?` (the test suite's own wrapping transaction is not joinable, so tests do not trip it). The `outside` adapter methods call the same guard.
4. **Signals are IO.** `Relay::Signals` publishes to Redis at once, best effort (a failure is logged and swallowed, as today). It no longer defers anything. The method that ran the transaction publishes after it returns. The same holds for waking a runner's op queue: `Operations::Queue.enqueue!` only inserts the row and returns it; whoever called it calls `Operations::Queue.wake(op)` after the transaction. `Operations::Run.call` does both and is outside.
5. **A missed signal or wake is covered by a mechanism that already exists:** the relay's reconcile pass (runner-relay.md) for a session or revocation signal, and the runner's next long-poll for an op wake. That is why best effort is enough.
6. **The `RunnerEnvironment` `after_save :signal_relay_machine_session` callback is removed.** Each place that changes a hold publishes `Relay::Signals.machine_session` itself, as the table of §7.2 says. `adapter_contract_test` (§12.5) asserts, with a recording double, that `release!`, `settle_abandoned!` and `end_registration!` (through their core caller) publish.
7. **One exception, named:** `Sessions::Lifecycle` publishes `session_ended` with `after_all_transactions_commit` (it is the sessions' owner, guarantee 5, outside `Runners`, and a session also ends from places that know nothing of runners). It stays, listed in the layering test's allowlist with this reason. Moving it would put a runner concern into every caller of `Sessions::Lifecycle`. The reviewer should confirm it (D17).

### 7.2 The adapter methods

`in tx` = may run inside a caller's transaction. `outside` = called with no transaction open (opens its own short ones). IO = anything beyond the database.

| Adapter method | Kind | IO, who runs it, when | If the process dies between the commit and the IO |
|---|---|---|---|
| `capabilities`, `launch_refusal`, `listed_environments`, `machine_counts`, `cleanup_waits_for_unheard?`, `new_environment` | in tx (reads or pure) | none | nothing to recover |
| `check_health` | outside | Coder (17d): HTTP to the Coder deployment through the seam, run by the method, called by `Management.check_health!` | the check is repeated by its schedule |
| `observe` | outside | Coder (17d): a Coder API read. `manual`: none, it reads `Liveness` | the scan repeats |
| `issue_registration!` | in tx | none (it writes a credential row) | no token was shown, none is left |
| `lock_registration_target!`, `register_machine!` | in tx | none | the whole register rolls back |
| `check_in!` | in tx | none | the whole check-in rolls back; the machine checks in again |
| `fail!`, `end_registration!` | in tx | none. State only. The IO is `teardown!`, run by the calling core method after the transaction | row is `tearing_down` with the workspace still alive: the reconciler (17d) calls `teardown!` again, it is idempotent. `manual`: no IO exists |
| `wait_for_environment!` | in tx | none (reads under the runner lock, raises) | none |
| `advance!` | outside | `manual`: none. Provisioned: Coder API and SSH, run by `advance!` itself, after `acquire!`'s transaction and outside every lock of ours; each step's result is saved under `Environments.locked` in its own short transaction | the step is repeated: each step is decided by the saved state and is idempotent (runner-coder.md §5.2). A row held by a session that never comes back is settled by `settle_abandoned!` |
| `release!` | outside | `manual`: the scrub or reset ops, sent and awaited with `Operations::Run`, run by `release!`; then `Environments.free!` or `fail!` in a short transaction. Provisioned: a state change only (`begin_teardown`) | `manual`: the row stays held after the scrub; `settle_abandoned!` frees it (guarantee 9: freed only after a scrub). Provisioned: see `fail!` |
| `teardown!` | outside | the IO of leaving service. `manual`: none. Coder: `Coder::Core::Allocator#delete(holder:)`, then `finish_teardown` in a short transaction on `:gone`. Run by the core method that changed the state, after its transaction; also by the reconciler | repeated by the reconciler, idempotent |
| `rebuild!` | in tx | none (`begin_teardown`); `teardown!` follows | as `fail!` |
| `settle_abandoned!` | outside | creates op rows and wakes them (`Queue.enqueue!`, then `wake` after its transaction). Never waits | the next sweep (it runs on a schedule) finds the row again |

### 7.3 The core methods

| Core method | Transaction | IO, and when | Crash between the commit and the IO |
|---|---|---|---|
| `Allocation.acquire!` | opens one under `Locks.runner_for_update!`: count, take or create a row with the hold, `new_environment`. Idempotent for a retried acquire | after it returns, outside the lock: `Adapter#advance!` (§7.2), then `Relay::Signals.machine_session` | the row is held, not ready. The Temporal activity retries `acquire!`, which finds the hold and continues; if the session never returns, `sweep_abandoned!` |
| `Allocation.release!` | none (outside). Each state change is a short transaction in the adapter | `Adapter#release!` (§7.2), then, when the state change moved the row to `tearing_down`, `Adapter#teardown!`, then `Relay::Signals.machine_session` | as `release!` and `fail!` in §7.2 |
| `Allocation.cleanup_ready?`, `.stop_first?` | none | none (reads) | none |
| `Allocation.sweep_abandoned!` | none; per environment, `settle_abandoned!` opens its own | the ops it created are woken, `teardown!` for rows it moved to `tearing_down`, `Relay::Signals` | the next sweep |
| `Allocation.scan_contact!` | one short transaction per session (`Sessions::Lifecycle.fail_if`, `Environments.let_go!` for a retired runner) | `Relay::Signals` after it | the relay reconcile pass |
| `Registration.issue_token!` | one, under `Locks.live_runner_shared!`: `Adapter#issue_registration!` | none | no token shown, none left |
| `Registration.register!` | one: `Locks.live_runner_shared!` → `lock_registration_target!` → token lock → `register_machine!` → `issue_pair!` | `Relay::Signals` after it | the machine registers again with the same token, which is consumed only by the commit |
| `Registration.check_in!` | one: `Environments.locked` → `fail!` or `check_in!` | `teardown!` when it failed the row, then `Relay::Signals` | the machine checks in again; a `tearing_down` row is the reconciler's |
| `Registration.refresh!` | one: `rotate_pair!` and, on reuse, `fail!` | `teardown!` after a reuse, then `Relay::Signals` | as `fail!` |
| `Registration.end_registration!` | one: `locked_under_runner` → `end_registration!` | `teardown!`, then `Relay::Signals` | as `fail!`. The machine's own `unregister` is repeated by the operator |
| `Registration.revoke_runner!`, `.delete_runner!` | **two**. First, one: the `revoke` event of the runner, `Credentials::Revocation.revoke_all!` (same transaction, so no pair issued concurrently survives, issuers lock the runner first), and for `delete_runner!` `deleted_at`. Then, per environment, a short one: `let_go!`, `Sessions::Lifecycle.fail_if`, `end_registration!` | after each environment: `teardown!`, `Relay::Signals`. A failure on one session or environment is logged and reported, and the loop goes on, as today | The runner is revoked and its credentials are gone, but sessions and environments are not ended yet. §7.4 |
| `Registration.finish_pending_retirements!` | the same per-environment transactions | the same | the next run |
| `Selection.resolve`, `.select` | none | none | none |
| `Management.form`, `.list_environments` | none | none | none |
| `Management.save!` | one (the record and its `ConfigSchema` rules) | none | none |
| `Management.check_health!` | none (outside) | `Adapter#check_health`, run by the adapter | repeated by the schedule |

### 7.4 The one new piece: finishing a retirement

Before this design the second step of a runner's retirement ran in an `after_all_transactions_commit` block, so a crash between the commit and the block left the same state: a revoked runner with live sessions and non-final environments. It was recovered, if at all, by `ScanDeadContainersActivity` (sessions of a retired runner lose contact and end) and by nothing for the environments. Now that the second step is plain code after the transaction, the same window is named, and a **recovery** is added: `Registration.finish_pending_retirements!(now:)` looks for environments that are not `gone` under a runner that is retired, and runs the same per-environment step. It is idempotent and is called by the existing `SettleAbandonedActivity` schedule, so no new schedule. This is not a behaviour change for a running system (it only acts after a crash), and it is the one addition of this design that is not a move. The reviewer should confirm it (D16).

## 8. Errors and constants shared by every type

| Today | Becomes | Why there |
|---|---|---|
| `Machines::NoMachine` | `Runners::Errors::NoEnvironment` (`reason` is `Reasons::UNREACHABLE`) | `AdmittedPhaseActivity` rescues it for every type; the name says "environment", not "machine". The message text does not change |
| `Machines::RUNNER_CAPACITY`, `Allocator::RUNNER_CAPACITY` | `Runners::Reasons::CAPACITY` (`"runner_capacity"`) | one definition; `SessionAdmission::WAIT_REASONS` reads it |
| `Allocator::RUNNER_PROVISIONING` | `Reasons::PROVISIONING` | same |
| `Machines::UNREACHABLE`, `Resolver::UNREACHABLE` | `Reasons::UNREACHABLE` | `Selection`, `NoEnvironment`, the manual adapter's refusal |
| `Resolver::UNAVAILABLE`, `FORBIDDEN`, `REASONS` | `Reasons::UNAVAILABLE`, `FORBIDDEN`, `Reasons::LAUNCH_REFUSALS` (`Resolver::REASONS` stays as an alias) | |
| `Allocator::Pending` | `Errors::Pending < ContainerRuntime::CapacityError` | raised by `Allocation.acquire!` |
| `Runners::ProvisionError`, `UnsupportedOperation` | `Errors::ProvisionError`, `Errors::UnsupportedOperation` | |
| (new) | `Errors::InTransaction`, `Errors::InvalidTransition` | the guard of §7.1 rule 3, and the strict `apply!` of §6.2 |
| `Resolver::Refused` | `Errors::Refused`, with `Resolver::Refused = Errors::Refused` kept so the callers (`SessionService`, `WorkflowService`) do not change | `Store::RunnerStatus.check!` (L4) raises it and a core module must not depend on another core module |
| `Credentials::Refused` | `Credentials::Refused`, in `infrastructure/credentials/refused.rb` | the gateway maps it to a status (`REFUSAL_STATUS`); the patterns document names it |

`Reasons` is plain data with no dependency, so a model (`SessionAdmission`) may read it, as `Runner` reads `ConfigSchema`. `ContainerRuntime::CapacityError` stays where it is: it is the platform's one wait signal, and adapters and core modules may raise it.

## 9. Entry points made explicit

### 9.1 The table

Every row of the task's table now ends in a core module: see §3.1. The rows that matched the hierarchy (machine revoke, unregister, launch check, health, runner form) keep their shape and change only the module name.

### 9.2 Runner revoke or delete

**It stops being a model callback.** `Runner` has two `after_save` callbacks on `saved_change_to_status?(to: "revoked")`: `revoke_credentials` and `end_sessions` (which defers `Revocation.end_sessions!` to after all transactions commit). The entry points are two controller actions (`revoke`, and `destroy` through `soft_delete!`), and the callback made the second one invisible. They become `Core::Registration.revoke_runner!(runner)` and `.delete_runner!(runner)`, with the two steps of §7.3: the transaction (the `revoke` event, `Credentials::Revocation.revoke_all!`, and `deleted_at` for a delete), then, as the method's next statements and not in a hook, the per-environment end: signal the relay, end each live session (`Environments.let_go!`, `Sessions::Lifecycle.fail_if`, the message of `Revocation.message`), `Adapter#end_registration!(environment, ended_by: REVOKED)` for every environment not `gone`, then `teardown!`.

`RunnerStateMachine#soft_delete!` is removed. A test (`runner_ownership_test.rb`, the same pattern as §6.2) fails when the `revoke` event of `Runner` is fired outside `Core::Registration`, so a console or a test cannot end a runner's registration by accident. The model keeps `revoked?`, `retired?` and the other predicates.

**Why not keep the callback.** The callback is the one place where a state change on a model starts a cascade across sessions, credentials and the relay, and it is reachable from any code that saves a runner. The two entry points are in controllers that already call a service; one more call is cheap, and the ownership test closes the gap.

## 10. Every `runner_type` and `origin` check outside an adapter

| Place | Check | Disposition |
|---|---|---|
| `Credentials.mint_registration!` | `manual?`, `coder?` | **Removed.** Two functions, §5.3 |
| `MachineRegistration.issue!` | `manual?` | **Removed.** `Adapter#issue_registration!`. The runner-release check (`no_runner_release`) runs first, then the adapter, so no token is minted for a refused request. For a type that registers no operator machine the refusal order is `no_runner_release` before `runner_not_manual`. This is not observable: no such type is creatable before 17e |
| `RunnerMachinesList` | `manual?` | **Removed.** `Adapter#listed_environments` |
| `Runner#machine_counts` | `manual?` | **Removed.** `Adapter#machine_counts` through `Management.list_environments` |
| `Registration.lock_bound_environment!` | `origin_allocated?` | **Removed.** `Adapter#lock_registration_target!`; the `Provisioned` one checks `being_built?` only (the state arms never mix) |
| `Credentials.lock_bindable_environment!` | `origin_allocated?` | **Removed.** `mint_bound_registration!` checks `provisioning` and the runner (§5.3) |
| `Registration.register!` | whether the token is bound to a row | **Removed.** The adapter trio of §5.2 |
| `Runner` validations | `manual?`/`coder?`: `max_environments` absence, `reuse_policy` inclusion, `integration` presence and absence, `integration_usable`; `DEFAULT_REUSE_POLICY[runner_type]` | **Moved to data.** `ConfigSchema` already holds per-type rules as data and pure functions, which the patterns document allows a validation to call. They become one table, `ConfigSchema.record_rules(type)` (`max_environments`, `reuse_policy` values and default, `integration`), and the model calls one function. Not an adapter method, because a type with no registered adapter (`coder` until 17d) must still validate, as the model suite for `coder` does today with the test adapter. `Runner#integration_usable` reads the runner's own association and stays |
| `Integration#coder?` and its uses in `app/resources`, `personal_tools`, `coder/*` | the integration's provider, not a runner's type | Out of scope: not a runner type |
| `ConfigSchema.for_type`, `Adapter.for_type`, `Management.form` | a type is the key of a table or of the registry | Justified: the registry and the data tables are where a type is allowed to be named |
| `RunnerResource`, `RunnerSummaryResource`, `RunnerBadgeResource` | expose `runner_type` | Justified: data for the UI, no decision |
| `Management.save!` | `runner.runner_type.present?` for the "not available yet" message | Justified: presence, not the value |
| `RunnerEnvironment` | `validates :display_name, presence: true, if: :origin_registered?` | Justified: an invariant of the row's own column, set by the adapter that created it. It does not read the runner's type |
| `RunnerEnvironment#being_built?`, `in_service?`, `out_of_service?`, the `free` scope | states | Not a type check: the state arms never mix, and these predicates are the one definition the patterns document names |
| `ScanDeadContainersActivity#bringing_up?` | `being_built?` | Same: a state. The scan reaches the adapter through `Allocation.scan_contact!`, no longer directly |
| The frontend (`runnerType`, capabilities) | | Out of scope (no UI here); 17e reads `capabilities` and `listed_environments`, not the type |

After the rework `rg 'runner_type|manual\?|coder\?|origin_(allocated|registered)' app/services/runners app/controllers app/temporal app/services/container_runtime` finds only the rows marked Justified, and the layering test (§12.5) holds the allowlist.

## 11. The Coder services, by the same layers

`app/services/coder` (17b, task #304, PR #919) is a second domain with its own entry points. It sits **below** the runner adapters: nothing in it knows runners, and `Runners::Adapters::Coder` (17d) is the only code of `Runners` that calls it. The same four layers apply, with the one difference that Coder has a single backend, so it has no adapter layer: the Core calls the infrastructure directly.

```
 L1  Entry points      InternalTools::Coder* (the coder_* tools) · Activities::Coder::ReapDeadWorkspacesActivity, SweepExpiredLocksActivity (and the legacy jobs that call them)
                       · the integrations controller · IntegrationCleanupService · Runners::Adapters::Coder (17d, through its seam)
      │ call
 L2  Core              Coder::Core::Allocator · Coder::Core::Commands (new) · Coder::Core::DeadWorkspaceReaper · Coder::Core::IntegrationService
      │ call
 L4  Infrastructure    Coder::Infrastructure::{WorkspaceService, LockService, QuarantineService, HealthCheck, SshRunner, TokenService, RepoBootstrap, Api, Pool, WorkspaceStatus}
```

Same call rule: a core module calls the infrastructure, never another core module; infrastructure never calls core. `Coder::Holder` (the `Data` value `LockService::Holder` today: `session(id)` or `environment(id)`) moves to the top of the namespace as `Coder::Holder`, because it is the one value both consumers pass in.

### 11.1 Where each file sits

| File (PR #919) | Layer, new name | Note |
|---|---|---|
| `allocator.rb` | L2 `Coder::Core::Allocator` | `allocate`, `delete(holder:)`; gains `release(workspace_name:)` and `.release_all_for_session(session)` as thin wrappers (§11.3) |
| (inside the tools) | L2 `Coder::Core::Commands` | `exec!`, `job_status`, `prepare_repo!`: the hold check, `touch` and the call that `coder_ssh_exec`, `coder_job_status` and `coder_prepare_repo` each repeat |
| `dead_workspace_reaper.rb` | L2 `Coder::Core::DeadWorkspaceReaper` | `reap_all`, called by the activity |
| `integration_service.rb` | L2 `Coder::Core::IntegrationService` | called by the integrations controller; `test` is called by the runner adapter |
| `workspace_service.rb`, `lock_service.rb`, `quarantine_service.rb`, `health_check.rb`, `ssh_runner.rb`, `token_service.rb`, `repo_bootstrap.rb`, `api.rb`, `pool.rb`, `workspace_status.rb` | L4 `Coder::Infrastructure::*` | same class names |

### 11.2 The call graph of each entry point

```
coder_allocate_machine   → Coder::Core::Allocator.new(integration:, holder: Holder.session(id)).allocate
coder_release_machine    → Coder::Core::Allocator#release(workspace_name:)                       (wraps LockService#release_owned)
coder_ssh_exec           → Coder::Core::Commands.exec!(integration:, holder:, workspace_name:, …)    (hold check, touch, SshRunner)
coder_job_status         → Coder::Core::Commands.job_status(…)
coder_prepare_repo       → Coder::Core::Commands.prepare_repo!(…)                              (hold check, touch, RepoBootstrap)
ReapDeadWorkspacesActivity → Coder::Core::DeadWorkspaceReaper.reap_all → WorkspaceService, HealthCheck, SshRunner, LockService
SweepExpiredLocksActivity  → Coder::Core::Allocator.sweep_expired_locks!                           (was IntegrationData…delete_all in the activity; wraps LockService)
IntegrationCleanupService  → Coder::Core::Allocator.release_all_for_session(session)               (was LockService.release_all_for_session)
IntegrationsController     → Coder::Core::IntegrationService
Runners::Adapters::Coder   → Adapters::Coder::Workspaces (the seam, §11.4) → Coder::Core::Allocator | Commands | IntegrationService
```

### 11.3 The two consumers of `Coder::Core::Allocator`

| Consumer | Holder | Call | Hold |
|---|---|---|---|
| The agents' tools (`coder_allocate_machine`) | `Holder.session(terminal_session.id)` | `allocate` (blocking: `wait: true`, a hash) | expires with the session's inactivity; swept; released by `coder_release_machine` or by the cleanup service |
| The runner adapter (17d) | `Holder.environment(runner_environment.id)` | `allocate(wait: false)` (a `Result`, `:ready` or `:pending`) and `delete(holder:)` | explicit: no expiry, never taken by another holder, never swept or reclaimed; ends only through `delete` or `release_owned` |

The tools keep their blocking mode and the session holder; the adapter uses the non-blocking mode and the explicit holder. Both are already built in #919. Neither consumer passes the other's holder kind, and `LockService` keeps the rule in one place (`Holder#explicit?`).

### 11.4 What 17d's adapter calls, and through which seam

`Runners::Adapters::Coder` calls only these, through **one seam class**, `Adapters::Coder::Workspaces.new(integration:)`, built from the runner's `integration` and passed to the adapter as a dependency (a test passes a recording one, as `Coder::HealthCheck` is passed `SshRunner` today). It holds no state between calls. The adapter references nothing else under `Coder::` (the layering test of §12.5 checks that `Coder::Core::` and `Coder::Holder` are the only constants named under `adapters/`).

| Call | Used for | Returns / raises, mapped by the adapter |
|---|---|---|
| `Coder::Holder.environment(environment.id)` | the holder of the explicit hold | a value |
| `Coder::Core::Allocator.new(integration:, holder:).allocate(wait: false)` | `provision`, `prepare` | `Result(:ready \| :pending, workspace, message)`; `ExhaustedError` → `ContainerRuntime::CapacityError` (`Reasons::CAPACITY`); `WorkspaceService::OperationError`, `QuotaError` → `Errors::ProvisionError` with Coder's message |
| `Coder::Core::Allocator#delete(holder:)` | `teardown!` | `:pending`, `:gone` |
| `Coder::Core::Commands.exec!(integration:, holder:, workspace_name:, …)` | the checks and the install in `inject_bootstrap` | output and exit code |
| `Coder::Core::IntegrationService#test` | `check_health` | the integration's own result |

Rules: the Coder services raise their own errors and know nothing of `Runners::Errors`; mapping is the adapter's. The adapter does its Coder IO **outside** `Environments.locked` (it is in `advance!` and `teardown!`, which are *outside* methods, §7.2) and saves each result under it. Lock rows of the integration (`integration_data`) are the integration's: the runner never writes them, it identifies its hold by `Holder.environment(id)`, which is the only coupling, by id. The hosted tools, the reaper and the sweep do not call `Runners`.

### 11.5 Transactions and IO in the Coder services

No Coder method holds a database transaction across an HTTP or SSH call: the lock rows are written with single atomic statements (`INSERT … ON CONFLICT`), not with a transaction around the call. Every `Coder::Core` method does IO and is called outside a transaction: the tools and activities are, and the adapter calls them from `advance!`, `teardown!` and `check_health`, which are *outside* methods. A crash in `allocate(wait: false)` leaves the holder's one workspace, which the next call continues (`held_by`); a crash in `delete` leaves a row `tearing_down` that the next `teardown!` repeats. Nothing in `app/services/coder` uses `after_commit` or `after_all_transactions_commit`.

### 11.6 What changes in PR #919, and in what order

Unlike #920 the Coder change is small and mechanical. In PR #919, in commits that each keep its tests green, **before** 17d starts (it is independent of the #920 rework):

| # | Commit | Proof |
|---|---|---|
| C1 | `git mv` into `core/` and `infrastructure/`, `Coder::Holder` extracted, constants renamed in the tools, the activities, the jobs, `IntegrationCleanupService` and the controller. No logic change | the Coder suites at their new paths, `coder_tools_test` |
| C2 | `Coder::Core::Commands` extracted from the three tools; `Allocator#release`, `.release_all_for_session` and `.sweep_expired_locks!` added as wrappers (the activity stops writing `IntegrationData` itself) | `coder_tools_test`, a test per extracted method, the activity tests |
| C3 | `test/services/coder/layering_test.rb`: infrastructure does not reference `Core`; a core file does not reference another `Core` constant; nothing under `app/services/coder` references `Runners`; no hook (§7.1 rule 2) | the new test |

If the reviewer prefers not to touch #919, the alternative is to leave `app/services/coder` flat and have the seam call `Coder::Allocator`, `Coder::SshRunner` and `Coder::LockService::Holder` as built; then the seam is the whole boundary and the tools keep calling infrastructure. That works, and loses only the layers inside Coder. This document recommends C1 to C3 because 17d would otherwise add a third caller of the hold-check code that two tools repeat.

## 12. The rework plan

### 12.1 Order of change in PR #920

PR #920 is reworked on its branch, rebased on `develop`, in commits that each keep the suites green. A commit is a move or a mechanical change unless its row says otherwise. The Coder commits of §11.6 do not depend on these and can go in parallel.

| # | Commit | Proof |
|---|---|---|
| 1 | `Runners::Reasons` and `Runners::Errors`; `NoMachine`, the constants, `Pending`, `ProvisionError`, `UnsupportedOperation`, `Refused` renamed, callers updated (`AdmittedPhaseActivity`, `SessionAdmission`, `Resolver`, `RunnerRuntime`) | the whole runner suite, `admitted_phase_activity` tests |
| 2 | Directories: `git mv` into `core/`, `adapters/`, `infrastructure/<area>/` (§4), `ManualAdapter` → `Adapters::Manual`, `Machines` split, `credentials.rb` and `operations.rb` split by method group. No logic change; a separate commit so `git blame` and review follow the files. The four core modules are made of the old files' methods unchanged | the suites, unchanged but for constants |
| 3 | `Store::Locks` and `Store::Environments` (`locked`, strict `apply!`, `create!`, `free!`, `let_go!`); the four state-change places call `apply!` with the `may_<event>?` checks of §6.2; ownership test added | `machines_test`, `runner_failed_machine_test`, `runner_session_launch_test`, `allocator_test`, the ownership test |
| 4 | Adapter interface: `ReleaseContext` replaces `runtime:`; `Operations::Run` and `Outcome` move down; `ContactLoss.lapsed?` and `GRACE` move to `Gateway::Liveness`; `fail!` and `end_registration!` become state-only and `teardown!` is added; `Adapters::Provisioned` replaces `Provisioning`; `FakeProvisionedAdapter` becomes its subclass | the same, plus the `Provisioned` step tests of 17c |
| 5 | Registration: `mint_unbound_registration!`/`mint_bound_registration!`, the three registration methods, `issue_registration!`, `check_in!`; `Core::Registration` (`issue_token!`, `register!`, `check_in!`, `end_registration!`); `rotate!` split into `rotate_pair!` and `refresh!` | the `register` conformance fixtures, `credentials_test`, the gateway tests |
| 6 | The session path: `Core::Allocation` (`acquire!`, `release!`, `cleanup_ready?`, `stop_first?`, `sweep_abandoned!`, `scan_contact!`); `RunnerRuntime` and the activities call it; `Allocator` and `Machines` are deleted | `runner_runtime_test`, `runner_runtime_contract_test`, the sweep and cleanup activity tests |
| 7 | **Hooks removed (§7).** `Operations::Queue.enqueue!` no longer wakes and the callers do; `Relay::Signals` publishes at once and each method that changes a hold publishes; the `RunnerEnvironment` `after_save` is deleted; `Store::Transactions.none_open!` guards the IO methods. This is the one commit with a changed call order, with the same effects | the sweep, cleanup and runtime tests with a recording signals double; a test per IO method that it raises `InTransaction` inside a transaction |
| 8 | `Registration.revoke_runner!`/`.delete_runner!` replace `Revocation` and the `Runner` callbacks; `soft_delete!` removed; `finish_pending_retirements!` added and called by `SettleAbandonedActivity` | the runner Revoke tests for both types; a crash test: the second step skipped, `finish_pending_retirements!` ends it |
| 9 | `Management` (`form`, `save!`, `check_health!`, `list_environments`), `ConfigSchema.record_rules`; the remaining checks of §10 | model tests, controller tests |
| 10 | `layering_test.rb` and the ownership tests; `runtime-layers.md` updated (§12.4) | the new tests |

### 12.2 What the rework must not change

Guarantees 1 to 12 of `runtime-layers.md`, as this table shows by where each is held after the move:

| Guarantee | Held by after the rework |
|---|---|
| 1 start fails through one path | `Allocation.acquire!` raises `Errors::NoEnvironment`, `ProvisionError`; `RunnerRuntime#create_container` unchanged |
| 2 only capacity waits | `Allocation.acquire!`, `Adapters::Manual#wait_for_environment!`, `Errors::Pending` |
| 3, 4, 5, 6, 10 | not touched: the activity, `ContainerService`, `Sessions::Lifecycle`, `RunnerRuntime#exec` |
| 7 contact loss keeps the slot | `Allocation.scan_contact!`, `RunnerRuntime#cleanup_ready?` → `Allocation.cleanup_ready?`, `Adapter#cleanup_waits_for_unheard?` |
| 8 one session per machine | `Allocation.acquire!`, `Store::Environments`, the unique index; `Operations::Queue.enqueue!` |
| 9 freed only after a scrub or reset | `Adapters::Manual#release!` then `Environments.free!`; `Allocation.sweep_abandoned!` |
| 11 fails only for its own failure | `Adapter#fail!` callers: `Registration.check_in!`, `.refresh!`, `Manual#release!`, `settle_abandoned!` |
| 12 Revoke ends every environment through its adapter | `Registration.end_registration!`, `.revoke_runner!` |

### 12.3 Details that are not pure moves

1. **`teardown!` after the commit.** In #920 the test adapter's `fail!` and `release!` call `teardown` inside the same call that changes state. For `manual` there is no teardown, so nothing changes. For a provisioned type the state change commits first and the IO follows, so a crash between them leaves a `tearing_down` row, which the reconciler of 17d drives (runner-coder.md §11). 17c ships no provisioned type, so the window exists only in the test adapter's tests.
2. **`refresh!`.** The reuse path used to call `Allocator.fail!` from inside `Credentials.rotate!`'s transaction. It now calls the adapter's state-only `fail!` from the core method inside the same transaction: the revocation and the failure still commit together.
3. **Strict `apply!`.** A state that the old code skipped silently (`transition!` returned without firing when `may_<event>?` was false) now raises unless the caller checked. The callers that relied on skipping are the four of §6.2 and carry the check; commit 3 finds any other by the suites failing with `InvalidTransition`.
4. **The hooks of §7.** The effects are the same and the order is the same (commit, then wake or publish), so no behaviour changes; the difference is that a caller that forgets a step now has no hook to cover it, which `adapter_contract_test` and the per-method tests of commit 7 check.

### 12.4 What `runtime-layers.md` says after 17c

The 17c rework replaces the layer diagram and the layer table of that document with §3 of this one (the `RunnerRuntime` row names the core modules it calls), replaces "Where differences between types live" with the adapter's methods of §5.2 and the rule of the call direction, changes `Machines`/`Allocator` to the new names in guarantees 1, 2, 5, 7 to 9, 11 and 12, adds the transaction and IO rules of §7.1, and rewrites "Adding a runtime or a runner type": a new type adds `adapters/<type>.rb` (or a subclass of `Adapters::Provisioned`), one `REGISTRY` entry, and a row in `ConfigSchema.record_rules`; it calls no core module and no layer above; nothing outside `adapters/` names it. 17d updates it again for the `coder` guarantees, as runner-coder.md §14 says.

### 12.5 Tests that prove it

- **The suites that must pass unchanged in behaviour:** `machines_test` (as `adapters/manual/availability_test` and the `core/allocation_test` cases), `runner_session_launch_test`, `runner_failed_machine_test`, `machines_concurrency_test` (as `allocation_concurrency_test`), the `register` conformance fixtures (`runner_protocol_conformance_test`), `runner_runtime_test`, `runner_runtime_contract_test`, `credentials_test`, `runner_gateway_*` tests, the cleanup and sweep activity tests, the model and state-machine tests of 17c. Only constants and class names change in them.
- **`test/services/runners/layering_test.rb` (new).** Reads the source of each directory, with comments stripped, and fails when: a file under `infrastructure/` references `Core::`, `Adapters::` or `Adapter.for`; a file under `adapters/` references `Core::`, `RunnerRuntime`, `ContainerRuntime.for_session`, or a `Coder::` constant other than `Coder::Core::` and `Coder::Holder`; a file under `core/` references another core module's constant; a file outside `adapters/` and the allowlist of §10 matches `runner_type|manual\?|coder\?|origin_(allocated|registered)`; a file under `app/services/runners` or a runner model contains `after_commit`, `after_rollback`, `after_all_transactions_commit` or an `after_save` that calls `Relay::` or `Operations::` (the allowlist holds the one entry of §7.1 rule 7); `Relay::Signals.` is called from a file outside `core/` and `adapters/`. The allowlist is a literal list in the test, each entry with its reason.
- **`runner_environment_ownership_test.rb` (new)** for the state events (§6.2), and **`runner_ownership_test.rb` (new)** for the runner's `revoke` (§9.2).
- **`adapter_contract_test.rb` (new).** For `Adapters::Manual` and the test adapter: every method of §5.2 is implemented (none raises `NotImplementedError`); each *in tx* method of §7.2 runs inside an outer transaction with no IO (a recording double for the Coder seam, the op queue wake and the relay signals asserts no call); each *outside* method raises `InTransaction` inside a transaction or, for the pure ones, does not; `fail!`, `end_registration!` and `teardown!` are idempotent when called twice; the signals of §7.1 rule 6 are published.
- **Strict `apply!`:** an event the state does not allow raises `InvalidTransition` and rolls back a multi-event call; a tolerant caller's `may_<event>?` check, inside `locked`, makes a repeated check-in, `fail!` and `end_registration!` no-ops.
- **Lock order.** The revoke-vs-acquire test of 17c stays, and a test that `Store::Locks` functions are the only callers of `Runner.lock` in `app/services/runners`.
- **Crash windows (§7.3):** a test per row that has a recovery: `acquire!` retried after the commit, `release!` skipped after the scrub then `settle_abandoned!`, `refresh!` then the reconciler's `teardown!` (test adapter), `revoke_runner!` skipped after step one then `finish_pending_retirements!`.
- **A manual runner's token cannot reach a bound registration, and the reverse:** one test per adapter on `issue_registration!`, `lock_registration_target!` and `register_machine!`, including the refusal of another runner's environment, a `gone` row and a wrong state.

### 12.6 What 17d builds on

17d (runner-coder.md §14) adds `Adapters::Coder < Adapters::Provisioned` and `Adapters::Coder::Workspaces` (§11.4), implements the hooks of §5.5, registers `coder`, and adds the reconciler as a method of `Core::Allocation` (`reconcile!`) that calls `Adapter#teardown!` and `Adapter#fail!`. 17d does not touch another core method, `Store::Environments`, `RunnerRuntime`, or the activities, and the layering test run is the first check of a reviewer. It needs the Coder commits C1 and C2 of §11.6 (or, in the alternative of §11.6, the seam over the flat classes).

## 13. Edits made to `runner-coder.md`

§5 (the allocator is now `Core::Allocation` and an infrastructure module), §6.1 (`end_registration!` is state-only with `teardown!`), §7.4 (the adapter methods, now the interface of §5.2 here), §8.1 and §8.4 (the two mint functions and the registration methods), and the 17c and 17d rows of §14 now point to this document for names and layout. The behaviour those sections describe does not change.

## 14. Edge cases and risks

- **A broad rename.** The rework touches every file of `app/services/runners`, `RunnerRuntime`, three activities, five controllers and the tests. Commit 2 is moves only and is reviewed as such. The old constants (`Runners::ManualAdapter`, `Runners::Machines`, `Runners::Allocator`) are removed, not aliased, so a stale reference fails loudly; `Resolver::Refused` and `Resolver::REASONS` are the two aliases kept (§8) because they are public to non-runner code.
- **Commit 7 is the riskiest.** Removing the hooks changes who publishes and wakes. A hold changed on a path that has no explicit publish would no longer reach the relay. The recording-double tests of commit 7 and the contract test list every site; the relay's reconcile pass is the net.
- **`FOR UPDATE` on the runner row for `manual`.** As runner-coder.md §15 already states; `Locks.runner_for_update!` keeps it. No change from #920.
- **The layering test is a source scan,** so it can be fooled by metaprogramming and fail on a comment. It strips comments before matching, and the allowlist is the one place a legitimate exception is recorded. It is a guard against the drift this task found, not a proof.
- **`Adapters::Provisioned` is an inheritance base for one real type.** It exists because 17c must exercise the arm before Coder, and `kubernetes` (DESIGN.md) is the second provisioned type. If `coder` and `kubernetes` diverge in the steps, the template method is the thing to split, not a reason to move code back up.
- **In-tx methods inside a caller's transaction.** An adapter that does IO in `fail!` would hold the credential-reuse transaction's locks across a network call. The contract test (§12.5) catches it for the test adapter and the Coder seam's recording double catches it for 17d.
- **A caller that skips the core module** (a console script calling `Environments.apply!` directly) is allowed by Ruby. The ownership tests cover the state events and the runner's `revoke`; nothing covers `Environments.free!`. It is named, not prevented.
- **The `ReleaseContext` carries a deadline computed from the Temporal activity.** It is built in `RunnerRuntime`, the one place that reads the activity context, so no adapter touches Temporal.
- **A retirement interrupted after its first step** is recovered by `finish_pending_retirements!` (§7.4), on the schedule of the abandoned-session sweep, so it may take one interval.
- **Refusal order for `issue_token!`** (§10) differs for a type that does not exist yet.
- **Four modules of several methods are larger files** than one verb per file. `Core::Registration` has eight methods and is the largest. The split rule is the area, not the size: if one grows past what a reader holds, the new file is a new area, not a verb.

## 15. Decisions and assumptions

| # | Decision | Source |
|---|---|---|
| D1 | Four layers, one-way calls, adapters below the core | The task's hierarchy; round 2 of the review keeps them |
| D2 | The second layer is a few `module_function` modules, one per area, each with several methods and named parameters | Review round 2 (item 1); implementation-patterns "A service takes named parameters"; `Registration`, `Operations` and `Credentials` today |
| D3 | Adapters are classes under `adapters/<type>`; the base class and registry stay `Runners::Adapter` | The task's "one directory per type"; `Adapter.for` has many callers |
| D4 | State events are fired only by `Store::Environments.apply!`, enforced by a test; **`apply!` raises on an event the state does not allow**, and a tolerant caller checks `may_<event>?` inside `locked` | The task; review round 2 (item 5); `Sessions::Lifecycle` and its ownership test as the model |
| D5 | State-changing adapter methods that run in a transaction (`fail!`, `end_registration!`) are state-only; the IO is `teardown!`, run by the core method after the commit | Needed so `fail!` can run inside `refresh!`'s transaction without IO under a lock; runner-coder.md §5.2 "IO outside the lock". Accepted in review round 2 |
| D6 | `ReleaseContext` (values and callables) replaces `runtime:` | The task: "the adapter calls the runtime, a layer above it" |
| D7 | `Runner` revoke and delete become `Core::Registration.revoke_runner!`/`.delete_runner!`, the model callbacks go | The task, item 6 |
| D8 | Per-type record rules (`reuse_policy`, `max_environments`, `integration`) are data in `ConfigSchema`, not an adapter method | A `coder` runner must validate before the adapter is registered; the patterns document allows a validation to call `ConfigSchema`. Stands (review round 2) |
| D9 | Registration is three adapter methods in the order of the locks, so the order runner → environment → credentials and the order of refusals do not change | runner-coder.md §6.1, §8.4; `Registration.register!` as built |
| D10 | `runtime-layers.md` is updated by the 17c rework, not by this pull request | It describes the code as built. Stands (review round 2) |
| D11 | A shared abstract `Adapters::Provisioned` | §5.5; the test adapter needs it in 17c |
| D12 | `Selection`, `Form`, `Save` and the health and list entries are grouped in `Core::Selection` and `Core::Management` | Review round 2 (item 1) |
| D13 | The second layer is named `Runners::Core` | Review round 2 (item 2). The task and `runtime-layers.md` already say "the core"; `UseCases` appears nowhere in `app/`; `Services` repeats the directory |
| D14 | Infrastructure is split in subdirectories by area: `store/`, `credentials/`, `operations/`, `gateway/`, `relay/` | Review round 2 (item 1) |
| D15 | Transaction and IO rules are per method (§7.2, §7.3); no hook of any kind; the caller runs the IO step as the next statement; a missed signal is covered by the relay reconcile pass or the next poll | Review round 2 (item 3) |
| D16 | `Registration.finish_pending_retirements!` recovers an interrupted retirement, on the existing abandoned-session schedule | The window exists today and is now explicit (§7.4). It is the one addition that is not a move; the reviewer confirms |
| D17 | `Sessions::Lifecycle`'s own `after_all_transactions_commit` for `session_ended` stays, in the allowlist | It is the sessions' owner and a session ends from many places; the reviewer confirms |
| D18 | The Coder services get the same layers: `Coder::Core` and `Coder::Infrastructure`, with `Coder::Holder`; the adapter reaches them through one seam; PR #919 gets commits C1 to C3 first (§11.6) | Review round 2 (item 4). The flat alternative is named in §11.6 |

## 16. Deferred

- **The reconciler** of runner-coder.md §11 stays in 17d, as `Core::Allocation.reconcile!`.
- **The Rebuild action** (17e) and its core method: the adapter method `rebuild!` exists; its caller is built with the page.
- **Unifying `Credentials::Refused` and `Errors::Refused`.** Two classes with the same shape and different mappings (gateway status table vs. the launch messages). Merging them changes the gateway's mapping and is not needed to remove a type check.
- **Splitting `RunnerRuntime`** (it is large). It stays an entry point that calls the core modules; its size is not a layering problem.
- **A `kubernetes` adapter.** `Provisioned` is its base when it comes; nothing here designs it.
- **The UI.** `capabilities` and `listed_environments` are the interface it will read; no frontend change here.
- **Moving `Sessions::Lifecycle`'s relay signal** out of its hook (D17).
- **Open questions: none.** Every decision above follows from the task, the review rounds, the repository, or the earlier design documents.
