# Technical debt and architecture review

A read-only review of the whole repository: what is worth rewriting, where the debt
and the duplicated code sit, and which architectural decisions cost the most. It is a
snapshot — line numbers refer to `develop` at `ec225a01d` and will drift.

## Contents

1. [How this was produced](#1-how-this-was-produced)
2. [Verdict](#2-verdict)
3. [The repository in numbers](#3-the-repository-in-numbers)
4. [Architectural decisions that cost the most](#4-architectural-decisions-that-cost-the-most)
5. [Likely defects found on the way](#5-likely-defects-found-on-the-way)
6. [Agent adapters and container runtimes](#6-agent-adapters-and-container-runtimes)
7. [Domain core, schema and Temporal](#7-domain-core-schema-and-temporal)
8. [HTTP edge, tools and integrations](#8-http-edge-tools-and-integrations)
9. [Frontend](#9-frontend)
10. [Go services, build, CI and dependencies](#10-go-services-build-ci-and-dependencies)
11. [Test suite](#11-test-suite)
12. [What is done well](#12-what-is-done-well)
13. [Suggested order of work](#13-suggested-order-of-work)

## 1. How this was produced

Five passes read the code in parallel, one per area: agent adapters and runtimes; the
domain core, schema and Temporal; the HTTP edge, tools and integrations; the frontend;
the Go services, build, CI and tests. Nothing was run — no tests, no linters, no
containers. Counts come from `grep` and `wc` over tracked files and are approximate.

What the findings rest on:

- **Checked a second time by hand**: the six items in
  [section 5](#5-likely-defects-found-on-the-way) marked *confirmed in code*.
- **Read once**: everything else. Each finding names the file and line it was read at.
- **Suspected**: an effect inferred from the code but not reproduced. These are marked
  *suspected* and should be reproduced before anyone acts on them.

Sizes are rough: **S** is hours to a day, **M** is days, **L** is a week or more and
usually several pull requests.

## 2. Verdict

The foundations are sound. The review found no authorization gap and no cross-tenant
lookup; Temporal workflow code is deterministic; no external call sits inside a database
transaction; the Go services and the CI pipeline are in good shape.

The debt is structural and concentrated. The largest files are also the files changed
most often, so the cost is paid on every feature:

- the same operation is implemented in up to three places (web/API, personal MCP tools,
  agent tools) and has started to drift;
- workflow-run state lives both in Postgres and in Temporal workflow memory;
- a handful of classes and components carry five to eight responsibilities each;
- several things done very often — a vendor HTTP client, an outbox relay, a resource
  list page, a form modal — have no shared implementation and are copied.

Over the last 90 days the repository took 692 commits: 266 `fix`, 245 `feat`, 19
`refactor`.

## 3. The repository in numbers

| Area | Files | Lines |
|---|---|---|
| `app/services` | 1,053 | 110k |
| `app/frontend` (with tests) | 1,022 | 150k |
| `app/controllers` | 282 | 19k |
| `app/models` | 169 | 16k |
| `test/` | 1,592 | 197k |
| `runner/` (Go) | 216 | 26k |
| `runner-relay/` (Go) | 30 | 5k |
| `pages/` (Go) | 44 | 6k |

The schema has 166 tables, 94 `jsonb` columns, 421 foreign keys and 696 indexes; there
are 427 migrations.

Files changed most often in 90 days, next to their size:

| File | Commits | Lines |
|---|---|---|
| `app/models/terminal_session.rb` | 35 | 725 |
| `app/services/agents/kiro_cli_adapter.rb` | 31 | 1,637 |
| `app/services/session_service.rb` | 30 | 470 |
| `app/frontend/shared/resources/integrations/IntegrationsContent.tsx` | 30 | 2,141 |
| `app/services/container_strategies/agent_session_strategy.rb` | 29 | 655 |
| `app/services/agents/base_adapter.rb` | 29 | 1,089 |
| `app/services/agents/claude_code_adapter.rb` | 28 | 1,606 |
| `app/models/integration.rb` | 27 | 625 |
| `app/models/company.rb` | 27 | 514 |
| `app/models/company_membership.rb` | 26 | 670 |
| `app/frontend/pages/Projects/Board/TaskDetailSidebar.tsx` | 25 | 2,484 |
| `app/controllers/web/company/projects/integrations_controller.rb` | 25 | 1,069 |

## 4. Architectural decisions that cost the most

### 4.1 Run state has two owners

`WorkflowService` writes run and step state to the database (`cancel`, `approve_step`,
`skip_step`) and then signals the Temporal workflow
(`app/services/workflow_service.rb:181-266`). The workflow keeps its own copy of the
decisions in memory (`@step_decisions`, `@retry_overrides`,
`@current_interactive_step_run_id`) and writes status back through activities.
`TemporalService#send_signal` returns `{ok: false}` instead of raising
(`app/services/temporal_service.rb:159-171`), and these callers discard the result. The
V2 workflow compensates by polling the database every 30–900 seconds.

**Direction.** Make the database the only authority and treat a signal as a wake-up
that carries no data. Delete the in-memory bookkeeping. **L**

### 4.2 V2 workflows inherit from V1

`WorkflowExecutionWorkflowV2` and `ContainerWorkflowV2` subclass V1 and override
private methods (`app/temporal/workflows/workflow_execution_workflow_v2.rb:16`,
`container_workflow_v2.rb:8`). Only V2 of the execution workflow is started, so V1's
wait paths are no longer the live code — yet any edit to V1 changes what V2 replays.
V1 `ContainerWorkflow` is still live for tools (`app/models/tool.rb:331`), so two
container lifecycles coexist (`PhaseActivity` and `AdmittedPhaseActivity`). There are
seven `patched(...)` sites and no `deprecate_patch`.

**Direction.** Flatten V2 into a standalone class, retire V1 once its histories have
drained, move tools onto the admitted path, and schedule patch retirement as
`docs/architecture/temporal-versioning.md` describes. **L**

### 4.3 One operation, three implementations

The same capability exists as a web/API controller action, a personal MCP tool and an
agent-session tool. `app/services/internal_tools/` (89 files, 5.3k lines) and
`app/services/personal_tools/` (136 files, 6.6k lines) hold near line-for-line copies
that have drifted:

- `session_log` returns 20 lines by default, `get_session_log` returns 200, under
  different payload keys;
- `board_update_task` and `update_board_task` carry the same assign/unassign block twice;
- 34 internal tools declare a raw `input_schema({...})` hash and 48 use the `param`
  DSL; personal tools are 125 DSL and 2 raw;
- only 5 of 88 internal tools go through `TaskService` (see
  [5.2](#52-agent-tools-bypass-taskservice)).

**Direction.** One operation object per capability (parameter schema, execute,
serialize) with two thin scope adapters: session-scoped and user-plus-policy. **L**

### 4.4 Runtime I/O reports transport failures as ordinary results

`exec`, `read_file` and `write_file` flatten transport failures into `false`, `nil` or
exit code 1 (`app/services/container_runtime/kubernetes_runtime.rb:186-225`, `:956-975`;
`docker_runtime.rb:118-143`). A Kubernetes stream cut before its status frame still
reports exit 0, so a `write_file` reads as written (`kubernetes_runtime.rb:947-954`,
acknowledged in a comment there). Callers compensate one by one: a tri-state
`file_presence` (`app/services/session_context_service.rb:924-969`), a stat after every
credential write (`app/services/agent_credentials_service.rb:138-153`), an `exec!`
variant.

**Direction.** Typed results or raise by default — `FileRead` already exists; add
`ExecResult` and `TransportError` — and treat a missing status frame as a failure. **M**

### 4.5 State handling has no single discipline

`ARCHITECTURE.md` says state machines are AASM. Eight classes use it. Another 25 models
declare `enumerize :state` or `:status`, and there are 147 direct state writes
(`update!(state:`, `update_columns(status:`, `update_all(state:`) across about 50 files.

- `StepRun` has eight states and seven `mark_*!` methods that call `update!(state:)`
  unconditionally (`app/models/step_run.rb:88-129`), so `completed → running` is legal.
  It is also written from outside at `app/services/session_service.rb:107` and
  `app/services/sessions/lifecycle.rb:332`.
- `WorkflowRun` uses AASM without `whiny_persistence` or `no_direct_assignment`
  (`app/state_machines/workflow_run_state_machine.rb:9`); `TerminalSession` has both.
- `company.update!(billing_state:)` is written from six sites
  (`app/controllers/webhooks/stripe_controller.rb:102,160,173`,
  `app/services/billing/marketplace_events.rb:198,277`, `billing/trial.rb:123`).
- Two of 44 `state`/`status` string columns have a database check constraint.

**Direction.** AASM or guarded conditional updates (`where(state: from)`) for `StepRun`;
harden `WorkflowRun` like `TerminalSession`; one transition method per state column;
check constraints on the core state columns. **M**

### 4.6 Six hand-built relays

`outbox_relay.rb`, `workflow_run_relay.rb`, `session_launch_relay.rb`,
`insights/relay.rb`, `pages/delivery.rb` and
`runners/infrastructure/operations/queue.rb`, plus three reconcilers, each define their
own state strings (`relay_state`, `launch_state`, `state`), claim style and attempt cap.
The weakest of them is described in [5.4](#54-the-trigger-event-outbox).

**Direction.** One outbox concern: claim stamp, backoff, maximum attempts, metrics. **M**

### 4.7 Business processes run from model callbacks

There are 70 after-style callbacks.

- `CompanyMembership` has 12 keyed on `saved_change_to_state? && state == "revoked"`
  (`app/models/company_membership.rb:193-219`): stop sessions, reassign projects, restore
  agency access, leave teams, notify. SCIM writes go through `after_save` driven by
  instance variables, including `user.update!(name:)` (`:141-146`, `:413-442`).
- `Integration` calls GitLab, Linear and Azure synchronously in `after_destroy_commit`
  (`app/models/integration.rb:44-56`, `:525-565`), with tokens stashed in instance
  variables by before-destroy hooks.
- `TriggerBinding` reconciles Temporal schedules in `after_commit`
  (`app/models/trigger_binding.rb:134-142`, `:553-559`).
- `Tool` and `AgentCredential` start Temporal workflows (`app/models/tool.rb:322-338`,
  `app/models/agent_credential.rb:642`); `PhaseActivity` reaches into the model with
  `tool.send(:build_strategy…)` (`app/temporal/activities/container/phase_activity.rb:58`).

**Direction.** Explicit operations (`Memberships::Revoke`, `Integrations::Disconnect`);
provider cleanup enqueued as a retryable job. **L**

### 4.8 Policies never see the record

`dynamic_authorize!` passes symbols such as `[:web, :company, :projects, :integrations]`
to Pundit (`app/controllers/concerns/authorization_concern.rb:6`), so all 110 policies
are headless. Rules that depend on a record live in scopes and inline checks:

- `app/controllers/web/company/projects/integrations_controller.rb:110`;
- `app/controllers/api/v1/terminal_sessions_controller.rb:19` (`viewer_for?`);
- `app/controllers/web/company/application_controller.rb:104`
  (`authorize_session_visibility!`);
- 48 ad-hoc `admin?` / `viewer?` / `super_admin?` calls outside `admin/`.

The permission flags the UI receives are computed a third time by hand
(`web/company/application_controller.rb:19-44`,
`web/company/projects/application_controller.rb:86-94`). Coverage itself is complete:
every `web/company` and `api/v1` action was cross-checked against its policy.

**Direction.** Pass the record where the rule is record-shaped, and derive the
`permissions` props from policy calls. **M**

### 4.9 Tenancy is stored twice

Ten tables (agents, assets, config_items, folders, mcp_servers, repositories,
session_concurrency_limits, skills, tools, workflows) carry both a polymorphic
`scope_type`/`scope_id` pair, which the application reads and writes, and
`company_id`/`project_id`, synced in `before_validation`/`before_save` and enforced by
check constraints (`app/models/concerns/tenant_columns.rb`).

Scoping is by convention: there is no `Current.company` and no default tenant scope.
Services, activities and jobs do 112 global `Model.find(id)` / `find_by(id:)` lookups
(71 in services, 20 in `app/temporal`, 21 in jobs) and rely on the caller having
authorized the id.

**Direction.** Make the real columns the primary representation and drop the
polymorphic pair; pass scoped relations into services instead of ids. **L**

### 4.10 The frontend's layering is nominal

The project describes itself as Feature-Sliced Design. Only `pages` and `shared` exist
(plus `layouts`); there are no widgets, features or entities. `shared/` holds 48.3k
lines against 40.3k in `pages/`, because page bodies live in `shared/resources/` —
8 of its 11 `*Content` components have exactly one importer. Steiger runs with five
rules off (`steiger.config.js:27-37`), and two ESLint import rules do the real
enforcement (`eslint.config.js:205-222`).

**Direction.** Either drop the claim and keep the two import rules, or add a real
feature layer. Either way, move single-consumer page bodies back beside their page, as
`docs/project/context.md:287` already asks. **M**, mechanical.

## 5. Likely defects found on the way

These are behaviours, not style. The first six were checked a second time in the code.

### 5.1 Usage is collected before credentials are refreshed on a workflow step

*Confirmed in code; effect suspected.* `AgentSessionStrategy#before_cleanup` documents
its order: "Refresh first… Collecting first would spend the run's last API call on an
expired token" (`app/services/container_strategies/agent_session_strategy.rb:210-219`).
`WorkflowStepStrategy#before_cleanup` is a hand copy of that method and calls
`collect_usage` before `persist_refreshed_credentials`
(`workflow_step_strategy.rb:28-29`). Suspected effect: usage for Kiro and Grok on a
workflow step is read with a stale token. Output collection is duplicated the same way
(`workflow_step_strategy.rb:72-133` and `agent_session_strategy.rb:503-554`).

**Fix.** A template method in the parent with `collect_outputs` and
`collect_metadata?` hooks. **S**

### 5.2 Agent tools bypass `TaskService`

*Confirmed in code.* `InternalTools::BoardCreateTask` calls `board.board_tasks.create!`
directly and replays only `announce_assignment`
(`app/services/internal_tools/board_create_task.rb:61-70`); `board_update_task.rb:84`
does `task.update!`. A task created or edited by an agent records no `task_created` /
`task_updated` activity, and creation skips the column's auto-trigger
(`record_pending_auto_trigger`, `app/services/task_service.rb:7-52`).
`board_add_comment`, `board_create_gate`, `board_manage_tags` and `board_attach_asset`
also write directly.

**Fix.** Route every board write through `TaskService` with an agent actor; `archive`
already takes `actor_type:`. **M**

### 5.3 Namespace NetworkPolicies are created once and never updated

*Confirmed in code.* `ensure_present` reads the object and creates it only on a 404
(`app/services/container_runtime/kubernetes_runtime.rb:1547-1558`). A policy changed in
code never reaches a project namespace that already exists. Only the auth middleware
has a repair path (`:1591-1633`). Each container create also issues about eleven GETs to
re-check the bootstrap (`:1497-1504`).

**Fix.** Stamp a spec-hash annotation, replace on mismatch, and cache "bootstrapped at
hash X" per namespace. **M**

### 5.4 The trigger-event outbox

*Confirmed in code.* `OutboxRelay#claim_ids` selects with `FOR UPDATE SKIP LOCKED`,
plucks the ids and commits (`app/services/outbox_relay.rb:48-56`), so the lock is
released before any work starts. Its sibling `WorkflowRunRelay` stamps
`relay_claimed_at`.

Read once:

- `stuck_for_relay` is `order(:id).limit(50)` and a failing event returns to `pending`
  with no backoff (`app/models/trigger_event.rb:24-45`), so 50 events that always fail
  starve everything newer;
- `RELAY_MAX_ATTEMPTS = 1000` on a per-minute schedule is about 16.7 hours, not the
  "~33h" its comment states;
- *suspected*: a re-dispatch repeats side effects that are not deduplicated, such as
  chat help and connect replies (`app/services/trigger_engine.rb:113-131`); run launches
  are deduplicated through `TriggerDispatch`.

**Fix.** `next_attempt_at` with exponential backoff, a claim stamp, ordering by it, and
deduplicated replies. **M**

### 5.5 `CreateStepRunActivity` is not idempotent

*Confirmed in schema.* With `force_new` the activity calls `StepRun.next_attempt!`,
which creates a row on every attempt
(`app/temporal/activities/workflow/create_step_run_activity.rb:10-14`). `step_runs` has
no unique index, and the default retry policy is five attempts
(`app/temporal/workflows/base.rb:74-78`): a lost acknowledgement duplicates the row.
The `find_or_create_by!` in the same activity has no unique index behind it either.

**Fix.** A unique index on `(workflow_run_id, step_id, retry_count)` and the attempt
number passed in from the workflow. **S**

### 5.6 `StepRun` accepts any transition

*Confirmed in code.* See [4.5](#45-state-handling-has-no-single-discipline).

### 5.7 Eleven activities skip the base wrapper

The activities under `app/temporal/activities/workflow/` define `execute`; the other 42
define `run`. Overriding `execute` bypasses `Activities::Base#execute`
(`app/temporal/activities/base.rb:18-30`): no `TemporalInput.wrap`, and
`RecordNotFound` / `RecordInvalid` are not mapped to non-retryable. `Step.find` on a
deleted step retries five times.

**Fix.** Rename to `run`. **S**

### 5.8 Vendor clients sleep on the request thread

Vendor clients `sleep` on throttling and 5xx — up to 10 s in
`app/services/jira/client.rb:96`, up to 30 s in `app/services/azure_devops/client.rb:145`,
plus backoff sleeps in six clients. They are reached from web actions such as
`integrations#test_connection`, `azure_devops_inspect` and `repositories#index`. A
throttled provider holds a Puma thread.

**Fix.** A no-wait mode for request-thread callers; move pickers to deferred props or a
background fetch. **M**

### 5.9 Five local CSRF readers

`app/frontend/pages/Auth/StepUpPage.tsx:16`, `SsoChoicePage.tsx:18` beside it, `app/frontend/pages/Profile/Security.tsx:60`,
`app/frontend/pages/Company/Settings/AccessPage.tsx:58` and
`app/frontend/shared/resources/integrations/azureDevopsShared.ts:102` read only the
`<meta>` tag. `app/frontend/shared/lib/apiFetch.ts:5-13` documents that the tag is stale after a sign-in without a
page load and reads the cookie first. *Suspected*: 422 responses on those flows after an
in-page sign-in.

**Fix.** Import `getCsrfToken` from `apiFetch`. **S**

### 5.10 Smaller ones

- Two token-refresh calls use `Net::HTTP.post_form` with no timeout while holding the
  refresh lease (`app/services/agents/antigravity_cli_adapter.rb:138`,
  `grok_adapter.rb:432`).
- `Slack::Client` builds three bare `Faraday.new` connections with no timeout
  (`app/services/slack/client.rb:147`, `:181`, `:218`).
- The Codex adapter keys MCP servers by raw `s.name` (`codex_adapter.rb:212`) where the
  others use `MCPServer.config_key_for`. *Suspected*: a wrong permission namespace for
  server names containing spaces.
- `Sessions::Lifecycle#notify_run` and `#signal_container_finished` rescue
  `StandardError` and only log (`app/services/sessions/lifecycle.rb:380`, `:435`).
  *Suspected*: a run left waiting, unless a reconciler covers it.
- `Api::V1::…::TasksController#index` applies `limit(params[:limit])` with no cap and
  no limit when the parameter is absent, although `PaginationConcern::MAX_PER_PAGE`
  exists.
- `terminal_sessions.company_id` is nullable while the model validates presence
  (`app/models/terminal_session.rb:221`).
- `bin/db_dump` calls `make db_dump`; the Makefile has no such target.

## 6. Agent adapters and container runtimes

### 6.1 Adapters are classes with eight concerns each — high, L

`app/services/agents/base_adapter.rb` exposes about 95 hook methods. One class per CLI
owns the credential file format, the launch command, the MCP config, OAuth refresh over
HTTP, the model catalogue, subscription quota, usage and cost parsing, and database
writes (`kiro_cli_adapter.rb:781`, `:1450-1464`; `claude_code_adapter.rb:771`).
`kiro_cli_adapter.rb` is 1,637 lines, `claude_code_adapter.rb` 1,606.

**Direction.** Split each CLI into `Credentials`, `Launch`, `McpConfig`, `Usage` and
`VendorApi` collaborators behind a thin facade. Kiro and Claude first.

### 6.2 Copy-paste across adapters

| What | Where | Size |
|---|---|---|
| `persist_usage_statistic` and `aggregate_events`, overwriting the row next to a shared `UsageStatistics::Accumulator` | `codex_adapter.rb:758-803`, `grok_adapter.rb:740-778`, `cursor_cli_adapter.rb:518-563`, `kiro_cli_adapter.rb:1446-1470` | S–M |
| JSON MCP config builder | `claude_code_adapter.rb:945-960`, `gemini_cli_adapter.rb:195-210`, `cursor_cli_adapter.rb:174-198`, `copilot_cli_adapter.rb:194-208`, `kiro_cli_adapter.rb:523-540`, `antigravity_cli_adapter.rb:420-435` | S–M |
| TOML MCP config builder and `toml_string` | `codex_adapter.rb:209-256`, `grok_adapter.rb:173-215` | S |
| OTLP attribute lookup, each accepting different value types | `claude_code_adapter.rb:1449-1459`, `gemini_cli_adapter.rb:471-495`, `codex_adapter.rb:602-618`, `kiro_cli_adapter.rb:1297-1300`, `copilot_cli_adapter.rb:473-479` | S |
| `decode_body` for proxy logs | `codex_adapter.rb:702-713`, `grok_adapter.rb:670-680` | S |
| `Net::HTTP.start(… open_timeout: 5, read_timeout: 10)` | nine sites: `claude_code_adapter.rb:1234,1279,1346`; `cursor_cli_adapter.rb:478,496`; `gemini_cli_adapter.rb:263`; `grok_adapter.rb:584`; `kiro_cli_adapter.rb:1033,1174` | M |

**Direction.** `UsageStatistics::Snapshot.write(session, events, source:)` with adapters
returning events only; `Agents::McpConfig::Json` and `::Toml`; `Otlp::Attributes` and a
proxy-log entry value object; one small `Agents::Http` client and a `RefreshResult`
value in place of the hand-rolled `{status:, detail:, permanent:}` hash.

### 6.3 Per-CLI knowledge lives in nine tables outside the adapters — medium, M

`agent_credentials_service.rb:15-24`, `container_strategies/agent_base_strategy.rb:12-54`,
`interactive_prompt_detector.rb:49-146`, `turn_end_detector.rb:41-92`,
`quota_error_detector.rb:117-124`, `bmad_method_injector.rb:12-21`,
`sessions/checks/no_output.rb:40` and `config/agent_runtimes.json`.

`SESSION_COMMANDS` (`agent_base_strategy.rb:40-54`) is dead and stale; only
`test/config/agent_runtimes_registry_test.rb:50` reads it.

**Direction.** Delete `SESSION_COMMANDS`, move `AUTH_COMMANDS` into the adapters, hang
the detectors off a runtime descriptor.

### 6.4 The adapter interface drifts — medium, S

- `codex_adapter.rb:168` adds a `workspace:` keyword no caller passes;
  `cursor_cli_adapter.rb:317` adds a third argument to `collect_usage`;
  `copilot_cli_adapter.rb:219` makes `callbacks:` optional.
- Capabilities are probed by `respond_to?` and by file name
  (`credential_capture.rb:28`, `:41`; `subscription_usage_service.rb:73`).
- Guards that can never be false: `agent_session_strategy.rb:482`, `:615`,
  `sessions/log_collector.rb:209` — the base class defines all three methods.

**Direction.** Declare capabilities in the base class with nil defaults, remove the
guards, add a contract test over every adapter.

### 6.5 `KubernetesRuntime` holds six responsibilities — high, L

`app/services/container_runtime/kubernetes_runtime.rb`, 2,023 lines:

- the exec protocol — `exec_via_websocket`, one 190-line method with about ten mutable
  locals shared across threads (`:788-975`);
- kube client and config bootstrap (`:1383-1495`);
- namespace, pull-secret and middleware provisioning (`:1497-1633`);
- eight NetworkPolicy builders (`:1635-1883`);
- Traefik routes and services (`:651-736`, `:1095-1155`, `:1885-1999`);
- pod spec and lifecycle (the rest).

**Direction.** Extract `Kubernetes::ExecSession`, `Kubernetes::NamespaceBootstrap`
(with the policies), `Kubernetes::Routing` and `Kubernetes::Clients`; the runtime keeps
the lifecycle.

Related: the exec command travels in the URL, and the code calls kubeclient private
methods (`:1049-1056`). Inline scripts and payloads become query strings — *suspected*
URL-size limits and exposure in API-server audit logs. Each `ContainerRuntime.build`
creates new clients and re-runs API discovery (`:1404-1436`). Pass payloads over stdin
or `write_file` and cache clients per process. **S–M**

### 6.6 `SessionContextService` is a 970-line provisioning script — medium, M–L

`app/services/session_context_service.rb:132-209` runs about eleven inject steps. The
class also owns three clone variants with `sleep 2` retries (`:663-734`), secret
resolution (`:802-893`) and file-merge strategies. Clone failures travel through
`session.metadata["failed_repos"]` (`:750-754`) and are read back by the strategy
through `session.reload` (`agent_session_strategy.rb:166-167`).

Two writers share one `config.toml` through a read-modify-write over exec
(`:895-947`; `codex_adapter.rb:138`, `:209`; `grok_adapter.rb:101`, `:173`): the
credential step writes the file, the MCP step reads, concatenates and rewrites it. It is
guarded today by a probe and a redundant `-c trust_level` flag (`codex_adapter.rb:184-188`).

**Direction.** A `Provisioning::Step` pipeline returning a result object, one
`RepositoryCloner`, and the adapter rendering the whole config file once.

### 6.7 `AgentCredential` and `AgentCredentialsService` — medium, M and S

`app/models/agent_credential.rb` mixes persistence with container I/O
(`write_to_container`, `:417-421`), refresh orchestration (`:460-505`), mail and error
reporting (`:676-697`) and a Temporal start in `after_commit` driven by a thread-local
mode (`:121-135`, `:632-650`).

`AgentCredentialsService` is used almost only as `.for(type).adapter`; four of its
methods have no caller in `app` or `lib` (`agent_credentials_service.rb:48-108`).

**Direction.** `AgentCredentials::Refresher` and `::RotationFanOut` services with the
fan-out as an explicit call; an `Agents.adapter_for(type)` registry and a small
`CredentialWriter`.

### 6.8 Smaller items

- CLI launch is timed by sleeps and screen-grep, and exit codes are ignored
  (`agent_base_strategy.rb:206-214`; `agent_session_strategy.rb:67-72`, `:415`). Inherent
  to driving a TUI, but failures are silent. Check the exit status and raise a
  `ProvisioningError`. **S**
- About 450 lines of shell live in Ruby heredocs in
  `app/services/coder/infrastructure/ssh_runner.rb` (`:297-333`, `:394-650`, `:681-739`).
  Inputs are validated, so injection risk is low; the script cannot be linted as shell.
  Move to `.sh` files with shellcheck in CI. **S**
- `SessionConfigResolver` implements each resolution twice
  (`session_config_resolver.rb:284-312` and `:417-436`; `:488-500` and `:459-476`). **S**
- `build_env_vars` generates and persists an editor token as a side effect
  (`agent_base_strategy.rb:125-126`). **S**

## 7. Domain core, schema and Temporal

The two largest items are [4.1](#41-run-state-has-two-owners) and
[4.2](#42-v2-workflows-inherit-from-v1); state handling is
[4.5](#45-state-handling-has-no-single-discipline), relays are
[4.6](#46-six-hand-built-relays), callbacks are
[4.7](#47-business-processes-run-from-model-callbacks).

### 7.1 `TemporalService` returns errors as values — medium, M

`start_workflow`, `send_signal` and `cancel_workflow` return `{ok: false}`
(`app/services/temporal_service.rb:112-215`); six bare call sites discard it
(`sessions/lifecycle.rb:171,197,417`, `cleanup_stale_activity.rb:134`, others).
`WorkflowService` alone returns `true`/`false` (`update`), a possibly unpersisted
record (`start`), raises (`dispatch!`), returns `{ok:, error:}` hashes (`retry_step`)
and returns nothing (`cancel`).

**Direction.** Raise in `TemporalService`, keep best-effort wrappers explicit, settle on
one result type.

### 7.2 Timeouts and retry policies are scattered literals — medium, S–M

107 lines carry `start_to_close_timeout` or `max_attempts` literals (300 s 21 times,
600 s 8, 30 s 7, 120 s 6; `max_attempts: 2` 39 times). The base default is a 3,600 s
timeout with five attempts (`app/temporal/workflows/base.rb:42-51`). Heartbeats are used
on one path (`container_workflow.rb:113`), so every other long activity is found dead
only at its timeout.

**Direction.** Named policy constants (`FAST_DB`, `K8S_OP`, `SWEEP`) and heartbeats for
anything over a minute.

### 7.3 Workflow retries recurse — low, S

`execute_step` → `wait_for_interactive_decision` / `recover_*` → `execute_step`
(`workflow_execution_workflow.rb:274,286,324,362`). Automatic retries are capped by
`max_retries`; a user-initiated retry is not, and there is no `continue_as_new`.
*Suspected*: a very long interactive run could approach history limits. Loop instead.

### 7.4 Session lifecycle has two parallel paths — medium, M

Every operation in `app/services/sessions/lifecycle.rb` (`:162-200`, `:400-420`)
branches on whether the session holds an unreleased admission: admission cancel plus a
Temporal cancel, or a direct AASM transition. `WorkflowService.cancel` opens its lock
through `SessionAdmissionService.transaction` (`workflow_service.rb:183`), an unrelated
class.

**Direction.** Put every session through admission and remove the direct branch.

### 7.5 Relations stored in `jsonb` — medium, M–L

- Id arrays with no foreign key, guarded only by `TenantIdsValidator` at write time:
  `workflow_runs.repository_ids`, `workflow_runs.input_asset_ids`,
  `steps.depends_on_step_ids`, `email_messages.asset_ids`.
- `WebhookEndpoint` is linked to `Integration` by `config->>'integration_id'`
  (`app/models/integration.rb:570`), unindexed.
- Webhook tenant routing reads `integrations.settings->>'team_id'`, `'cloud_id'`,
  `'organization_id'`, `'tenant_id'` and `'gitlab_user_id'` in nine places with no
  expression index.
- `app/models/gate.rb:115,121,133,156` query `metadata->>'build_id'`,
  `'pull_request_id'` and `'external_repository_id'`, which have no index.
- The session-to-step-run link exists twice: `step_runs.terminal_session_id` and
  `terminal_sessions.metadata['step_run_id']` (`terminal_session.rb:540`). The page link
  exists only as `metadata['page_id']` (`:549`).

**Direction.** Promote to columns or join tables, continuing the resource-links
foreign-key migration.

### 7.6 Missing foreign keys and indexes — medium, M

- No foreign key: `config_item_accesses`, `session_config_items`, `operator_actions`.
- Neither foreign key nor index: `tracker_operations` and `pull_request_operations`
  (`terminal_session_id`, `user_id`, `workflow_id`, `workflow_run_id`),
  `azure_devops_operations` (`terminal_session_id`, `user_id`),
  `tracker_attachments.tracker_operation_id`, `project_teams.last_picked_user_id`.
- Foreign key but no index, so each parent delete scans: `chat_messages.workflow_run_id`,
  `users.last_company_id`, `entity_versions.company_id` and `author_id`,
  `notifications.actor_id`.
- 58 of 696 indexes are single-column prefixes of a composite index on the same table.

**Direction.** One migration batch; `NOT NULL` after a backfill check.

### 7.7 `app/services` has no single convention — medium, L, incremental

1,051 files: 115 flat top-level files beside 74 namespaces.

- Shapes: 76 `*_service.rb`, 26 files with `def self.call`, 113 with `def call`, 218
  with `execute`, 236 using `module_function`, 70 with `class << self`.
- Outcomes: 72 `Result = Struct/Data` definitions, 123 custom error classes, 665
  `return nil` / `return false`, 229 `rescue StandardError`.
- One concept across several layouts: 18 flat `session_*.rb` plus `sessions/`;
  `container_service.rb`, `container_service/`, `container_runtime/` and
  `container_strategies/`; analytics as more than ten flat `*_service.rb`.

**Direction.** Write the convention down — a namespace per bounded context, one rule for
result versus raise — and move flat files when they are touched.

### 7.8 Smaller items

- Soft delete has three vocabularies: `deleted_at` on seven tables, `archived_at` on
  five, and scopes named `active`, `not_deleted` or `unarchived`, where `active` also
  means enabled or running on other models. Converge on `Archivable`. **M**
- `default_scope { order(:position) }` on `Step` (`app/models/step.rb:48`) forces
  `unscoped` / `unscope(:order)` at about nine sites. Replace with an `ordered` scope. **S**
- Dead or stale: `terminal_sessions.artifacts_path` (no reference outside its
  migration); `terminal_sessions.temporal_run_id` (written once, never read);
  `TerminalSession#store_mcp_key_for_older_pods` (a previous-release shim);
  `Coder::SweepExpiredLocksJob`, `Coder::ReapDeadWorkspacesJob` and
  `ContainerRuntime::SweepOrphanedResourcesJob` (duplicate Temporal activities, no
  callers); an `if/else` with identical branches at `phase_activity.rb:68-74`. **S**

## 8. HTTP edge, tools and integrations

The tool duplication is [4.3](#43-one-operation-three-implementations); the policy model
is [4.8](#48-policies-never-see-the-record).

### 8.1 `IntegrationsController` is N providers × M actions — high, L

`app/controllers/web/company/projects/integrations_controller.rb`, 1,069 lines: 31
public actions for about twelve providers. Dispatch is `case params[:provider]` in
`create` (l.38) and an `if integration.x?` ladder in `update` (l.55-80).

- It reads `params[:…]` 73 times and has one `permit`.
- It has 32 `rescue` clauses and ten hand-built `*_props` methods; the cloud-access and
  insights props (l.478-616) are unrelated to the rest.
- Domain writes sit in the controller (`integration.settings = …; save!`, l.1040-1047).
- `IntegrationsPolicy` is 31 one-liners equal to `manage_integrations?`, so the
  company-wide admin rule lives in the controller (l.110, l.618-630).

`config/routes/web.rb` is one 1,011-line file with about 30 custom routes on
`integrations` alone.

**Direction.** A controller per provider under `integrations/` and a provider registry
(connect, update, test, props); the `build_service` hash at l.129 is already the seed of
one. The routes file splits as a consequence.

### 8.2 No shared HTTP layer — medium, M–L

`Faraday.new` appears 34 times in 30 files, about 30 more files use `Net::HTTP`, and
several use Octokit. Seven vendor clients hand-write the same status-to-error ladder,
retry and `OutcomeUnknown` logic (`jira/client.rb:60-110`,
`azure_devops/client.rb:105-156`, `bitbucket/client.rb:68-127`, `gitlab/rest.rb:68-92`,
`youtrack/client.rb:57-135`, `linear/client.rb:55-71`,
`github/projects_api.rb:347-398`). `MAX_RETRIES = 2` is defined six times and
`OutcomeUnknown` five. `faraday-retry` is used only in `slack/client.rb`.

Error layering is inconsistent: the Linear, YouTrack, GitLab and GitHub clients raise
`Trackers::Error` directly, so a transport client depends on the tracker port even when
it serves repositories or pull requests. Jira and Azure keep their own hierarchy and
translate in the provider.

**Direction.** One `Http::VendorClient` base (timeouts, retry policy, error taxonomy,
logging); vendor errors translated at the port.

### 8.3 The trigger surface is mirrored by hand — medium, S–M

The permit list in
`app/controllers/api/v1/projects/workflows/triggers_controller.rb:187-197` is repeated
as `BINDING_FIELDS` in `app/services/personal_tools/workflow_trigger_support.rb:20-25`,
commented as mirroring the controller. The rescue ladder is duplicated too. The two
authorize differently: `TriggersPolicy#create?` against `WorkflowsPolicy#update?`.
`WorkflowTriggers::Creator` is shared; update has no shared service (controller l.47-74).

**Direction.** `WorkflowTriggers::Updater` and one attribute whitelist constant.

### 8.4 Business logic in webhook controllers — medium, M

`app/controllers/webhooks/stripe_controller.rb` (275 lines) holds `activate`, `follow`,
`ended`, `payment_failed`, `paid`, `block` and `refuse_second_payer` as private
controller methods run synchronously in the request.
`webhooks/github_controller.rb:37-107` has the same shape on a smaller scale.

**Direction.** `Billing::StripeEvents`, with the controller verifying and dispatching.

### 8.5 `MCP::OauthDiscoveryService` — medium, M

738 lines and 51 methods (`app/services/mcp/oauth_discovery_service.rb`):
protected-resource probing, authorization-server metadata discovery, dynamic client
registration, client-metadata-document clients, persistence, caching and its own HTTP
layer (l.593-665). The code-exchange call lives in the controller instead
(`app/controllers/web/oauth_controller.rb:414-446`).

**Direction.** Split into discovery, registration and a shared safe fetcher; move the
exchange to `Oauth::TokenService`.

### 8.6 Error responses come in four shapes — medium, M

`{ error: "text" }` 84 times, `{ errors: [...] }` 29 times, `{ error: code, message: }`
in integrations, `{ ok: false, error:, message: }` in
`webhooks/bitbucket_forge_controller.rb:99`.
`api/v1/terminal_sessions_controller.rb:46-49` returns both `error:` and `errors:` from
one action. `:unprocessable_entity` appears 55 times and `:unprocessable_content` 21.
Controllers hold 228 inline `rescue` clauses against 19 `rescue_from`.

**Direction.** One error renderer (`code`, `message`, `details`) and more `rescue_from`
for domain error bases.

### 8.7 Shared Inertia props are recomputed on every request — medium, S–M

`web/application_controller.rb:24-95` and `web/company/application_controller.rb:17-44`
share everything as `InertiaRails.always`, so partial and cable-triggered reloads pay
for sidebar projects, favourites, trial, marketplace and inbox count;
`Billing::Payer.for(current_company)` is called three times. `current_project` always
loads `with_computed_counts` — five correlated subqueries (`app/models/project.rb:69-77`)
— on every project page and API call. `project: project_props` is passed explicitly in
19 actions although the base controller shares it.

**Direction.** Memoize per request, make the counts opt-in, drop the redundant prop.

### 8.8 Index pages are unpaginated — medium, M

`workflows#index` ships every workflow with all steps and sub-steps; agents, skills,
tools, repositories and config items load whole tables plus archived rows.
`skills#index` runs `Skills::CatalogSearch` on every render. No N+1 was confirmed —
index actions carry deliberate `includes`.

**Direction.** Cap limits, defer the catalogs, slim the workflows list payload.

### 8.9 Smaller items

- Machine endpoints inherit the cookie-auth base and opt out with
  `skip_before_action … raise: false`
  (`api/v1/internal/application_controller.rb:12-19`); a guard added to the base later
  applies or not silently. Use a separate `ActionController::API` base. **S**
- Session-key authentication is copied four times (`git_credentials_controller.rb:14-17`,
  `azure_git_credentials_controller.rb:20-23`, `cloud_credentials_controller.rb:28-31`,
  `agent_credential_sync_controller.rb:51-54`), with a fifth variant at
  `mcp_controller.rb:64`. One concern parameterised by key class. **S**
- `require_auth` / `require_signed_in` is redefined privately in 24 controllers. Named
  base classes: public, signed-in, no-company. **S**
- All params are key-transformed globally (`application_controller.rb:38-52`); six
  controllers override `preserved_param_paths` and about eight use `to_unsafe_h` to
  recover verbatim keys. Low urgency. **M**

## 9. Frontend

Paths in this section are relative to `app/frontend/`. Layering is
[4.10](#410-the-frontends-layering-is-nominal).

### 9.1 Three components carry most of the churn — high

| Component | Lines | State | What is tangled |
|---|---|---|---|
| `pages/Projects/Board/TaskDetailSidebar.tsx` | 2,484 | 24 `useState`, 12 API calls, 12 `router.reload`, 113 inline styles | comments, asset upload, gates, task editing and workflow triggering in one closure; header, properties and body are JSX held in local constants (`:726`, `:850`, `:1002`, `:1354`). It has no test file of its own. |
| `shared/resources/integrations/IntegrationsContent.tsx` | 2,141 | 54 `useState`, 21 `useCallback` | every provider's dialog state; four inline forms with hand-written dirty checks (`:407-431`); about 20 modals mounted (`:1718-2135`) |
| `shared/resources/triggers/TriggerFormPanel.tsx` | 1,900 | 36 `useState`, 98 inline styles | seven forms in one, a `kind ===` ladder in both submit (`:310-347`) and JSX, no form library |

**Direction.**

- `TaskDetailSidebar`: extract `TaskComments` (nine of the state variables, `:403-412`),
  `TaskAssetsTab`, `TaskGatesPanel` and `TaskPropertiesPanel`. The API helpers at
  `:225-318` are already module-level. **M**
- `IntegrationsContent`: move the four inline forms into modal files with
  `@mantine/form`, as other providers have; replace the per-provider open/target pairs
  with one `activeDialog` discriminated union. **M**
- `TriggerFormPanel`: tracker, pull-request and email kinds are already extracted as
  `*TriggerFields` plus a value object; do the same for column, schedule, chat and
  webhook. **M**

### 9.2 Nothing shared for the things done most often — medium

- **List pages** are copies of one skeleton: the same view/search/edit/delete state and
  the same `PageHeader` → `EmptyState` → `ResourceTableShell` → `Table` tree
  (`shared/resources/tools/ToolsContent.tsx:60-65,180-193`,
  `agents/AgentsContent.tsx:40-45,144-156`,
  `repositories/RepositoriesContent.tsx:52-55,176-188`). Delete is done two ways:
  `Delete*Modal` wrappers in five files, `modals.openConfirmModal` in about thirty. **M**
- **Form modals** repeat reset-on-open and submit plumbing
  (`config-items/ConfigItemFormModal.tsx:55-68`, `agents/AgentFormModal.tsx:75-88`,
  `mcp-servers/McpServerFormModal.tsx:205-222`, `runners/RunnerFormModal.tsx:132-139`),
  each with an `exhaustive-deps` disable — eleven such disables, all this pattern. **S–M**
- **Forms** use three approaches: `@mantine/form` in 18 files, Inertia `useForm` in 10,
  and 91 of 117 files that render inputs use neither. **M**, incremental
- **Server state** is hand-rolled: "effect on open → clear → fetch → set" in each modal,
  about 150 boolean loading flags, 34 error states, 114 `catch` blocks, and 56
  stringly-typed `router.reload({ only: [...] })` lists. **M**

**Direction.** A `useResourceList` hook, a `useResourceForm({ opened, item, toValues,
basePath })` hook, a small `useApiResource(url, { enabled })` hook, and `only` keys
typed per page. No query library is needed for this.

### 9.3 Three raw-`fetch` wrappers duplicate `apiRequest` — medium, S

`shared/resources/integrations/requestJson.ts:4`,
`shared/resources/integrations/azureDevopsShared.ts:101`, and private wrappers in
`pages/Auth/PasswordlessOptions.tsx:13`, `pages/Auth/StepUpPage.tsx:21` and
`pages/Profile/Security.tsx:65`. None gets the step-up redirect or the typed `ApiError`
that `apiFetch` provides; 22 files use `requestJson` or `postJson`.

**Direction.** Re-implement the wrappers on `apiRequest`.

### 9.4 Thirty-two pages cast their props — medium, S

`usePage<{ props: Props }>().props as unknown as Props` passes the wrong generic and
casts it away (`pages/Projects/Tools/ToolsPage.tsx:18`,
`pages/Projects/Skills/SkillsPage.tsx:21`,
`pages/Projects/Overview/OverviewPage.tsx:161`). There are 45 `as unknown as` in 34
files, and the frozen allowlist in `eslint.config.js:127-163` lists 35 files.

**Direction.** Take props as the component argument or use `usePage<Props>().props`.
Mechanical, and it empties most of the allowlist.

### 9.5 Dead "company context" branches — medium, S

`isProjectContext = basePath.includes('projects')` sniffs the URL
(`shared/resources/integrations/IntegrationsContent.tsx:230`,
`agents/AgentsContent.tsx:48`, `repositories/RepositoriesContent.tsx:57`). The only
callers pass project paths, so it is always true; it is referenced 17, 4 and 6 times.

**Direction.** Delete the flag and its false branches.

### 9.6 `shared/ui` is not a UI kit — medium, S–M

`shared/ui/AppSidebar.tsx` (1,433 lines, ten components) imports
`shared/components/CreateProjectModal`, `FeedbackModal`, the inbox hook and the product
tour (`:54-60`). Ten of 27 `shared/ui/*.tsx` files import `@inertiajs/react`, and six
`shared/lib` files import from `shared/ui`.

**Direction.** Move the sidebar to its own folder with one file per part; move shared
types out of `shared/ui/types.ts`.

### 9.7 Smaller items

- The agent-auth terminal flow is duplicated: `pages/Profile/Show.tsx:753-773` and
  `pages/Onboarding/OnboardingPage.tsx:132-153` poll identically; `Show.tsx:722-750`
  hand-rolls a cable subscription where Onboarding uses `useInertiaCableStream`.
  Extract `useAgentAuthSession`. **S–M**
- Theme tokens hold for colour, not for size: 903 inline `style={{` in 150 files, 244
  `fz={n}` pixel literals, nine hover effects done by mutating `e.currentTarget.style`.
  Add font-size tokens; move hover to CSS modules when a giant is touched. **M**
- No `React.memo` anywhere, against 223 `useCallback` and 134 `useMemo` — most of those
  callbacks buy nothing. *Suspected*: typing in the task drawer re-renders the whole
  tree. Mostly solved by the splits in 9.1.
- `shared/resources/triggers/types.ts:5` is a hand-written snake_case type with 36
  optional fields among camelCase generated ones. Serialize triggers through an Alba
  resource. **S–M**
- `pages/Docs/data/pages/index.ts:1-63` statically imports 63 markdown files, about
  950 KB, into the Docs chunk. Split by dynamic import. **S**
- `sass-embedded` has no `.scss` file to compile (*suspected* unused); `date-fns` (seven
  files) and `dayjs` (three files) are both in use. **S**

## 10. Go services, build, CI and dependencies

### 10.1 The runner protocol is half schema-defined — high, M

JSON Schemas cover the five runner-to-gateway requests and one relay request
(`app/services/runners/infrastructure/gateway/protocol_schema.rb:20-22`). Operation
payloads from gateway to runner, such as `container.start`, and all responses are a
hand-built Ruby hash on one side (`app/services/container_runtime/runner_runtime.rb:590-603`)
and hand-written Go structs on the other (`runner/internal/protocol/types.go`,
`runner/internal/docker/container.go:55-74`). The 114 shared fixtures are the only thing
holding them together; Go ignores unknown fields, so a field outside a fixture drifts
silently.

The pages-to-Rails internal API has no shared contract at all
(`pages/internal/rails/client.go`), and neither does the relay's `holders` answer
(`runner-relay/internal/rails/client.go:41`).

**Direction.** Schemas for operation payloads and responses, outgoing payloads validated
in the Rails test environment, and the fixture pattern reused for pages and relay.

### 10.2 Automation skips parts of the repository — medium, S

- Dependabot's `gomod` entry covers only `/docker/otlp-ingest`
  (`.github/dependabot.yml:96-97`); `runner/`, `runner-relay/` and `pages/` are absent.
  `runner/go.mod:36` has `golang.org/x/sys v0.33.0` against v0.48.0 in the other two.
- `docker/otlp-ingest` is its own Go module with a legacy module name and an older Go
  version; its `main_test.go` runs in no CI job. It ships with no format, vet or test
  gate.
- The three Go CI jobs are near-identical 45-line blocks
  (`.github/workflows/ci.yml:300-430`); the `runner` job lacks the `go mod tidy` drift
  check the other two have. None runs a linter or a vulnerability check.

**Direction.** One matrix over the four modules, with a linter; add the directories to
Dependabot.

### 10.3 The in-container watcher — medium, S and M

`docker/base/watcher/package.json` has no lockfile, and `npm install --production` runs
in every agent Dockerfile (for example `docker/codex/Dockerfile:38-41`), beside CLIs
that are pinned by checksum. `docker/base/watcher/index.js` is a 1,015-line file — file
watcher, WebSocket server, upload handling and authentication — with 136 lines of tests.

**Direction.** Commit a lockfile, use `npm ci`, install once in the base image; split
the file into modules and extend the tests.

### 10.4 CI cost — medium, S–M

Every check job builds the development image and runs `rails db:create db:migrate`
through 427 migrations (`.github/workflows/code-check.yml`) instead of loading
`db/schema.rb`. *Suspected*: the production image is built but never booted in CI.

**Direction.** `db:schema:load` — `SchemaParityTest` already guards parity — and a
production-image boot smoke test.

### 10.5 Smaller items

- `runner-relay/internal/{config,admin,rails}` and `pages/internal/{config,admin,rails}`
  duplicate their scaffolding. Extract when a third service appears. **M**
- The pages service exposes `/healthz` and `/readyz` but no metrics; the relay serves
  Prometheus. **S**
- Base images float: `alpine:3.22` in the runner Dockerfiles against `3.24` elsewhere,
  `golang:1.27-alpine` against 1.27.4 in `go.mod`, one `:latest` in
  `docker-compose.yml:358`. No digests, while Actions are pinned by SHA. **S**
- Two mocking libraries (`mocha` and `minitest-mock`, the latter in 11 files). **S**
- 294 environment keys, 94 documented in `.env.example`. There is one reader
  (`Settings`, enforced by a cop), but only six variables are checked at boot. Add a
  schema check. **M**
- A few swallowed errors in Go: `runner/internal/docker/session.go:197-198` ignores a
  failed stdin copy to exec, so a truncated stdin is silent. **S**
- `youtrack-app/` and `bitbucket-app/` are live integrations with no tests or lint.
  `skills/` and `references/` are runtime inputs that sit at the root looking like
  documentation. **S**
- `docs/index.md` entries run to paragraph length. **S**

## 11. Test suite

`test/` is larger than the Ruby application it covers (197k lines against roughly 160k).

### 11.1 The suite mocks more than its doctrine allows — high, L

`docs/testing.md:54-76` says internal collaborators are real by default. The suite has
1,662 `.stubs(`, 703 `.expects(` and 257 `mock(` across 446 files. The heaviest:
`test/services/container_runtime/kubernetes_runtime_test.rb` (169),
`agent_session_strategy_test.rb` (127), `session_context_service_test.rb` (110). The
two custom cops catch only `any_instance` and vendor stubbing; "never stub the class
under test" has no enforcement, and 248 hits stub a local named `service`, `adapter`,
`runtime` or `strategy` (a heuristic, *suspected* violations).

**Direction.** A cop for stubbing the described class, then the top ten files moved
onto the existing fakes.

### 11.2 Giant test files mirror giant units — high, L

Twelve test files exceed 1,000 lines: `claude_code_adapter_test.rb` (2,133),
`kubernetes_runtime_test.rb` (1,748), `ssh_runner_test.rb` (1,511),
`session_context_service_test.rb` (1,486), `agent_session_strategy_test.rb` (1,441).
The Metrics cops are off (`.rubocop.yml:2`), so nothing caps size in `app` or `test`.

**Direction.** Split alongside the service splits; enable `Metrics/ClassLength` with a
ratchet.

### 11.3 Smaller items

- Almost every test is database-backed: 11,404 `create(:` against 496 `build(:` and no
  `build_stubbed`. This fits the doctrine and is the main cost of the suite. Use `build`
  for pure validation and policy tests. **M**
- `test/services/coder/infrastructure/ssh_runner_test.rb` holds 13 of the suite's 18
  `sleep` calls and a `skip` on a race (`:1472`). Inject a clock or a condition
  variable. **M**

## 12. What is done well

**Security and tenancy**

- Authorization runs by default on every `web/company` and `api/v1` action;
  `verify_authorized` is on in test and development; a missing policy fails closed to
  403; a verb-level guard backstops read-only roles.
- Record lookups go through `Project.for_user`, `current_company.x` or a project scope.
  The few bare `find_by(id:)` calls are followed by an ownership check.
- Tenant integrity is enforced in the database: composite foreign keys on
  `(id, company_id)`, ten tenant check constraints, `num_nonnulls` ownership checks.
- `SafeHttp` pins the vetted IP against DNS rebinding; webhook verifiers use
  `secure_compare` on the raw body, with payload caps and deduplication.
- Shell quoting is disciplined: `Shellwords` almost everywhere, argv arrays for exec,
  credentials passed through the environment and stdin.

**Orchestration**

- Workflow code is deterministic: no clock, database, random or environment access;
  all I/O goes through activities. A written versioning policy and replay histories
  exist.
- No external call was found inside a transaction or `with_lock` block among 167.
- `TerminalSession` state is properly guarded: AASM with `no_direct_assignment` and
  `whiny_persistence`, one writer (`Sessions::Lifecycle`).
- Dispatch is idempotent: per-run workflow ids with `reject_duplicate`, dedup keys, a
  unique index on `(user_id, idempotency_key)`.

**Structure**

- `BaseAdapter` has no per-CLI conditionals, and one runtime-type branch exists outside
  the runtimes: polymorphism holds.
- `ContainerRuntime::BaseRuntime` is a real, documented contract all three runtimes
  implement.
- `Trackers::Provider` is a real port: value objects, scope checks, six providers over
  separate vendor clients.
- Credential refresh is carefully built: a lease, a row lock with a rotation guard, one
  `renew!` path that records outcomes, write verification.
- Comments record measured vendor behaviour.

**Frontend**

- `strict` TypeScript; two real `any`; no `@ts-ignore`; 17 `eslint-disable` lines.
- Inertia pages are lazy; the terminal is dynamically imported; stale-chunk guards exist.
- `apiFetch` / `apiRequest` / `apiMutate` is a good small client, and 141 files use
  generated route helpers.
- Realtime is one pattern, and every interval and subscription checked has cleanup.
- 269 test files for 478 sources, ten `vi.mock` calls, snapshots banned.

**Go, CI and configuration**

- Go: contexts from `signal.NotifyContext`, three panics (all invariant checks), no
  mutable globals, more test than production code in the runner, run with `-race`.
- The runner protocol has a stated source of truth, versioned schemas and fixtures run
  by both languages.
- Every Action is pinned by SHA; one aggregate gate; no retries; no `|| true` on tests.
- One `Settings` reader enforced by a cop; three feature flags in a validated registry.
- Lint debt is small and frozen; no git or fork gems; `vendor/` is empty.

## 13. Suggested order of work

### First: small, and each removes a real failure

| # | Change | Section | Size |
|---|---|---|---|
| 1 | Refresh credentials before collecting usage on a workflow step | 5.1 | S |
| 2 | Unique index on `step_runs (workflow_run_id, step_id, retry_count)` | 5.5 | S |
| 3 | Rename `execute` to `run` in eleven activities | 5.7 | S |
| 4 | Claim stamp and backoff in the trigger-event outbox | 5.4 | M |
| 5 | Agent board tools through `TaskService` | 5.2 | M |
| 6 | Transition guards on `StepRun` | 4.5 | M |
| 7 | Timeouts on the two refresh calls and the Slack client | 5.10 | S |
| 8 | Central CSRF reader; remove the prop casts | 5.9, 9.4 | S |
| 9 | Dependabot and CI for every Go module; watcher lockfile | 10.2, 10.3 | S |
| 10 | Delete the dead code listed in 6.3, 6.7, 7.8 and 9.5 | — | S |

### Next: medium, and each removes a class of problem

- Reconcile namespace NetworkPolicies by spec hash (5.3).
- Typed results for runtime I/O (4.4).
- One vendor HTTP client base, with a no-wait mode for request threads (8.2, 5.8).
- One outbox concern for the six relays (4.6).
- Split the three large frontend components along seams that already exist (9.1).
- Shared hooks for resource lists, form modals and fetch-on-open (9.2).
- The foreign-key and index batch (7.6).
- A cop against stubbing the class under test (11.1).

### Rewrites worth planning

- A single authority for run state, and V2 workflows flattened (4.1, 4.2).
- The Kiro and Claude adapters and `KubernetesRuntime` split into collaborators
  (6.1, 6.5).
- The two tool trees merged into one operation per capability (4.3).
- `IntegrationsController` split per provider (8.1).
- Callback-driven processes moved into explicit operations (4.7).
