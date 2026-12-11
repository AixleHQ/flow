# Runner management on the personal MCP server

**Status:** proposed (task #335). Written against `develop` after #1088.
**Parent:** [DESIGN.md](./DESIGN.md) (§3.2 policies, §2.7 config keys, §6.3 "Add machine", §11 UI), [runner-layers.md](./runner-layers.md) (the `Runners::Interface` boundary).

## 1. Overview

The personal MCP server (`/mcp`, every call runs as the user) can set a step's `runner_id` but has no tool to see or manage a runner. Runners are managed only on two pages: the company's (`Web::Company::RunnersController`) and the project's (`Web::Company::Projects::RunnersController`).

This design adds thirteen tools so an MCP client can do everything those pages do, under the same rules. The rules are not copied: the tools call the same policies, the same `Runners::Interface` methods and the same model and `ConfigSchema` validation as the controllers.

Out of scope (task): any change to how runners behave.

## 2. Approach

### 2.1 Tools

All tools are `audience :user`, tagged `:runners`, and live in `app/services/personal_tools/` as one class per tool, with the shared code in `PersonalTools::RunnerSupport` (the `*_support.rb` convention of `project_team_support.rb`).

| Tool | Does | Policy query | Annotations |
| --- | --- | --- | --- |
| `list_runner_types` | Types the form offers: `runner_type`, `capabilities`, `config_schema` (JSON Schema of `config`) | none (any signed-in user; no tenant data) | `read_only` |
| `list_runners` | Runners usable in a project (its own and the company's), or a company's own | `index?` | `read_only` |
| `get_runner` | One runner in full | `show?` | `read_only` |
| `list_runner_environments` | Machines of a `manual` runner, or environments of a provisioned one | `show?` | `read_only` |
| `create_runner` | Creates a runner | `create?` | |
| `update_runner` | Edits name, limits, `reuse_policy`, `config` | `update?` | |
| `disable_runner`, `enable_runner` | The `disable` / `enable` events | `disable?` / `enable?` | |
| `check_runner` | Runs the runner's health check now | `check?` (new, see §4) | |
| `add_runner_machine` | Tells how to add a machine to a `manual` runner. Mints nothing (§2.4) | `registration_token?` | `read_only` |
| `revoke_runner` | Revokes the runner, its credentials, its sessions and machines | `revoke?` | `destructive` |
| `delete_runner` | Soft delete, revokes in the same write | `destroy?` | `destructive` |
| `revoke_runner_environment` | Revokes one machine or environment | `revoke?` | `destructive` |

Names follow the verb_noun style of the existing tools. `disable`/`enable` stay two tools because they are two policy queries and two events in the UI.

### 2.2 Scope: which runners a call reaches

A runner is a company runner (`project_id` null) or a project runner. Every runner tool takes **exactly one** of `project_id` and `company_id`; both or neither is an error. There is no "sole membership" fallback (`resolve_company!` without an id), so a client that forgets `project_id` cannot create a company runner by accident.

| Call | Lookup | Same as the UI |
| --- | --- | --- |
| `list_runners` / `get_runner` / `list_runner_environments` with `project_id` | `Runner.visible_for_project(project)` | project page `visible_runners` |
| the same with `company_id` | `company.runners.not_deleted.company_level` | company page `company_runners` |
| any write with `project_id` | `project.runners.not_deleted` | project page `own_runners`. A company runner is **not found** |
| any write with `company_id` | `company.runners.not_deleted.company_level` | company page. A project's runner is not found |
| `create_runner` with `project_id` / `company_id` | `project.runners.new(company: project.company, created_by: user)` / `company.runners.new(project: nil, created_by: user)` | `create` of each controller |

The project comes from `find_project!` and the company from `resolve_company!(params[:company_id])`, which already apply the token's company reach and the "unproven company" refusal (`PersonalTools::Base`). A runner id outside the lookup is `NotFoundError`, never "not allowed", as in the UI.

Order of checks, as in the UI (the feature gate runs before authorization): find project or company → feature gate → `authorize!` → find runner.

- **Feature gate.** `Feature.enabled?(:external_runners, company: company)`. When off, the tool answers an error "External runners are not enabled for this company". It cannot be hidden from `tools/list`: the list is per user, the flag per company. `RunnerSupport#require_runners!(company)` does this for every tool.
- **Policy.** `authorize!(record, query, policy: Web::Company::RunnersPolicy, company: company)` for `company_id`, and `Web::Company::Projects::RunnersPolicy` with `project:` for `project_id`. Company runners are managed by a company admin; project runners by a company admin or the project's owner (`manage?`). Any project member may read. The tools add no rule of their own.
- **`can_manage`.** `list_runners` and `get_runner` return `can_manage` as the UI's props do (`update?`, and for a project call also `runner.project_id == project.id`), so a client knows before it tries a write.

### 2.3 Reuse, and the three small refactors it needs

The controllers hold three things a tool must share. Each moves into `Runners::Core::Management` behind a `Runners::Interface` delegation, and the controllers call the new methods too, so there is one definition. No behaviour changes.

1. **The permitted fields.** `Management.form_attributes(params, creating:)` takes `ActionController::Parameters`, which `implementation-patterns.md` forbids for a service. Add `Management.permitted_attributes(hash, creating:)` (named parameters, a plain hash): `name`, `max_concurrency`, `max_environments`, `reuse_policy`, `config`, and `runner_type` and `integration_id` **only when `creating`**. `form_attributes` becomes `params.require(:runner)` plus a call to it. This is where "fields that never change" are defined, once.
2. **The state events.** Both controllers carry the same private `transition(event, done)`. Add `Management.transition(runner, event)`: returns `false` when `may_<event>?` is false, else fires `<event>!` and returns `true`. The controllers and the tools use it. The refusal text stays "A #{status} runner cannot be #{done}", built by each caller (a controller's alert, a tool's error). `revoke` keeps its own guard (`may_revoke?`) before `revoke_runner!`.
3. **The runner type catalog.** `Management.runner_types` mixes the data with web shaping (`DeepKeyCamelizer.verbatim`, `_preserveKeys`). Split it: `Management.type_catalog` returns plain hashes (`runner_type`, `config_schema`, `capabilities`); `runner_types` wraps it for the page, unchanged. `list_runner_types` uses `type_catalog`, so a tool answer has plain snake_case keys and the schema's own keys (`container.network`) untouched.

New delegations in `Runners::Interface`: `permitted_attributes`, `transition_runner!`, `type_catalog`, and `check_runner!` (§2.5). The tools reference only `Runners::Interface` (layering test).

Saving is the UI's path: `runner.assign_attributes(Runners::Interface.permitted_attributes(...))`, then `Runners::Interface.save_runner(runner)`. `save` returns `false` with the reasons on the runner (type not available, name taken, config refused). The tool answers `error(runner.errors.full_messages.to_sentence)`, as `CreateRepository` does for `RecordInvalid`. So the schema validation per type, the privileged-mount gate (`docker_socket` needs `container.allow_privileged_mounts`), the writable-mount acknowledgement and `integration_usable` all apply through `Runner`'s validations, with no copy in the tool.

**`update_runner` refuses, in the tool, a call that names `runner_type` or `integration_id`** ("cannot be changed after the runner is created; create a new runner"). The UI drops them silently (`permit`); a client that is told nothing would believe the change happened. The input schema of `update_runner` does not declare them either.

**Integration of a `coder` runner.** `create_runner` takes `integration_id`, resolved with `Integration.coder_for_runner(company:, project:)` (the scope the page's picker uses), so another tenant's integration reads as not found. Ids come from `list_integrations` (it lists Coder). The tool never handles an integration's credentials.

### 2.4 Secrets: the registration token

A registration token plus the install command lets a machine join the runner and receive the launching user's agent credential (`RunnersPolicy` comment). Returned through MCP it enters the client's transcript and logs. The server's rule today is "secrets never travel over this server" (`INSTRUCTIONS`), and integrations are connected through a setup URL (`get_integration_setup_url`).

**Decision: `add_runner_machine` returns no token and no install command.** It checks the same preconditions as `registration_token` (runner is `manual`, not retired, `registration_token?` allowed) and returns the runner's page URL, built like `GetIntegrationSetupUrl` (`company_settings_runner_url` / `company_project_runner_url` with `Settings.domain`, `Settings.protocol`), with the instruction "open it and press Add machine". The user mints the token in the browser, where it is shown once with `Cache-Control: no-store`. `RunnerRegistrationResource` is never used by a tool.

Alternatives: return the token (rejected: a credential in an LLM context, and a prompt-injected client could add a machine of its own); return it only on an explicit flag (rejected for now: same exposure, one more parameter to explain). A user who wants it in a script can ask for it later (§9).

Nothing else secret exists. `config` holds mounts, image and limits, no values. Machine `facts` and `first_seen_ip` are already on the runner page for every project member.

### 2.5 Health and the connection check

The UI has no "check now": health runs on a schedule and once at creation (`Management.check_created!`). The task asks for the check as a tool, so `check_runner` calls `Management.check_runner!(runner)` (new delegation `Runners::Interface.check_runner!`), the method the schedule and the creation already use. It applies the result under the runner's lock and returns whether status or reason changed.

- Only a live runner is checked (the `Runner.live` scope: not deleted, status in `HEALTH_STATES`). A disabled or revoked one is refused with the same "A #{status} runner cannot be checked" sentence. Add the record predicate `Runner#live?` next to the scope (verify `Runner.new.respond_to?(:live?)` is false first, per the predicate rules); the scope and the predicate read one constant.
- The authorization is a new `check?` on both policies, equal to `update?`: the check calls the integration's host (Coder) and can move the status. The company policy gets `def check? = admin?`, the project policy `def check? = manage?`.
- The Coder adapter already caches the integration verification (`Adapters::Coder` check window), so repeated calls do not hit Coder each time. No extra throttle.
- The answer is `{ status, status_reason, changed, last_seen_at, health }`.

### 2.6 What each read returns

Existing Alba resources, with `params: { snake_keys: true }` as the other tools do.

- `list_runners`: `RunnerResource` per runner (`includes(:created_by, :environments, :integration)` as the pages do), plus `can_manage`. Type, `status`, `status_reason`, `capabilities`, `machines` counts, `last_seen_at`, `scope`.
- `get_runner`: `RunnerDetailResource < RunnerResource`, adding `health` (the stored `runners.health` jsonb, the integration check cache). The rest of "in full" is already in `RunnerResource`: `config` (only what the runner sets; the type's defaults are in `list_runner_types`), `reuse_policy`, `max_concurrency`, `max_environments`, `integration`, `last_seen_at`.
- `list_runner_environments`: `{ kind: "machines" | "environments", items: [...] }`, following `RunnerMachinesList` (`provisioned?` picks the resource). `items` are `RunnerEnvironmentResource` (state, `state_reason`, `session_id`, `runner_version`, `last_heartbeat_at`, `workspace_url`) or `RunnerMachineDetailResource < RunnerMachineResource`, adding `auto_update` and `facts`. The page resources stay unchanged, so no Inertia prop or TypeScript type changes. Reads go through `Runners::Interface.list_environments`.

### 2.7 Config keys added later

The tools carry no list of keys. `config` is an object validated by `Runner` against `ConfigSchema` (`config_matches_schema`), and the keys offered are the data `list_runner_types` reads (`ConfigSchema.for_type` through the adapter). Row 20f declares `execution_mode` and `host.agent_sudo` in `ConfigSchema` and drops `later: true`; from then both appear in `list_runner_types` and are validated on `create_runner` and `update_runner` with no change in the tools. Row 20f's immutability refusal (`execution_mode_locked`) lives in the save path (`Management.update` in its design), so the tools must reach the same entry as the controllers: both go through `Runners::Interface.save_runner`. Whoever builds 20f puts the rule there and adds a test that goes through `update_runner` (§6).

Two consequences to record for row 20f:
- `external_runners_host` is specified to "hide only the UI". With MCP, a user could set `execution_mode: host` with the flag off. If that is not wanted, 20f must make `save`/`type_catalog` read the flag. This design makes that possible without a tool change: `type_catalog` and `save` are the shared points. It is a question for 20f (§9), not decided here.
- The tool descriptions name no key. `create_runner` and `update_runner` say "see `list_runner_types` for the keys and their schema".

### 2.8 Destructive and sensitive actions

- `revoke_runner`, `delete_runner`, `revoke_runner_environment` declare `destructive` in the `tool do` block (as `delete_project_team`, `stop_session` do), and their descriptions start with "Destructive: ... Ask the user first." The description says what ends: the runner's credentials, its running sessions and machines (`revoke`), the same plus the soft delete (`delete`), one machine and the session it holds (environment).
- `Tools::PersonalMCPGuides::INSTRUCTIONS` adds the three names to the "Ask the user before anything destructive" list.
- `create_runner` and `update_runner` are not destructive but are the sensitive ones. Their descriptions say: `container.allow_privileged_mounts`, `container.docker_socket`, writable mounts and `container.network`/`pid` `host` give the agent access to the machine; set them only when the user asked for them by name. The tools do not gate them (the UI does not either; the model's rules do).
- Annotations are display hints only. The control is the policy.

### 2.9 Aixle Builder

`BuilderToolset.definitions` serves every `audience :user` tool that requires `project_id`. These tools take `project_id` or `company_id` (neither required), so none would qualify today, but that would rest on a detail of the schema. Add all thirteen names to `BuilderToolset::EXCLUDED`: a builder agent writes its own instructions into a runner's trust boundary, and nothing in the task asks for it. A test asserts none is served.

### 2.10 Server instructions and system reference

- `INSTRUCTIONS`: one sentence in "The shape of the world": runners (a company's or a project's own) are where a step's session runs; `list_runners` gives the ids; a step takes one as `runner_id` (`create_workflow_step`, `update_workflow_step`) and a run as `runner_id` (`trigger_workflow`); `list_runner_types` before `create_runner`. The destructive list gains the three tools; the secrets bullet gains "a machine's registration token is minted in the browser (`add_runner_machine` returns the page)".
- `CATALOG_GROUPS` gets `{ tag: :runners, title: "Runners", blurb: ... }`. Without it the tools show under "Other" (a test, `catalog_groups covers every servable tool exactly once`, still passes, but the picker reads worse).
- `references/aixle-system-reference.md`: a Runner entity in §1 or §6 (company or project scope, types, status, environments, which list tool gives the id, how `runner_id` attaches to a workflow, a run, a step) and the step table's `runner_id` row links to it.
- Docs for people: `docs/user-guide/mcp.md` lists the runner tools; `app/frontend/pages/Docs/data/pages/runners.md` gets a short "From MCP" paragraph. Both in the implementation PR (see `docs/index.md` rules).

## 3. Data model changes

None. No migration. New resources `RunnerDetailResource`, `RunnerMachineDetailResource` only add attributes to a subclass.

## 4. API / interface changes

| Where | Change |
| --- | --- |
| `Runners::Core::Management` | `permitted_attributes`, `transition`, `type_catalog`; `form_attributes` and `runner_types` rewritten on them |
| `Runners::Interface` | delegations `permitted_attributes`, `transition_runner!`, `type_catalog`, `check_runner!` |
| `Runner` | predicate `live?` |
| `Web::Company::RunnersPolicy`, `Web::Company::Projects::RunnersPolicy` | `check?` |
| the two runners controllers | call `permitted_attributes` (through `form_attributes`) and `transition_runner!` |
| `PersonalTools` | thirteen tool classes and `RunnerSupport` |
| `Tools::BuilderToolset::EXCLUDED`, `Tools::PersonalMCPGuides` | as §2.8–2.10 |

No HTTP route, no web page, no wire format of the runner gateway changes.

## 5. Implementation steps

1. **Management refactors** (§2.3): the three methods, the Interface delegations, the two controllers switched to `transition_runner!`. Existing controller and service tests must pass unchanged.
2. **Policies and model:** `check?` on both policies (policy tests next to `test/policies/`), `Runner#live?`.
3. **Resources:** `RunnerDetailResource`, `RunnerMachineDetailResource`.
4. **`PersonalTools::RunnerSupport`:** `scope_from_params!` (exactly one of `project_id` / `company_id`, through `find_project!` / `resolve_company!`), `require_runners!`, `policy_for(scope)`, `find_runner!(scope)` and `runner_lookup(scope, write:)` (the table of §2.2), `serialize_runner`. Included by the thirteen classes.
5. **Read tools**, then **write tools**, in the order of the table. Each `execute` follows the existing shape: find → gate → `authorize!` → act → `success(...)`.
6. **Builder exclusion, instructions, catalog group, system reference** (§2.8–2.10).
7. **Docs** (§2.10) and a `CHANGELOG.md` entry (the implementation PR; this design PR has none).
8. **Add `needs-second-review`** to the task when implementation starts (Alex, 2026-12-11): a gap in the checks would let a client manage runners it should not reach.

## 6. Testing approach

Conventions: `test/integration/personal_mcp_*_test.rb` call `/mcp` with a token (`call_tool` as in `personal_mcp_project_teams_test.rb`); handler logic in `test/services/personal_tools/`; FactoryBot only, sequences for names. A new `test/integration/personal_mcp_runners_test.rb` covers:

- **Reads:** a project member lists the project's runners and the company's; sees `can_manage: false`; `get_runner` returns `config`, `health`, `integration` for a `coder` runner; `list_runner_environments` returns machines for `manual` and environments for `coder`, with `auto_update` on a machine.
- **Writes happy path:** create (company and project), update, disable, enable, check, revoke, delete, revoke environment (the session it held ends, as the UI test asserts).
- **Required QA cases (Alex, 2026-12-11):** a user without the right (a project collaborator who is not owner or admin; a company member who is not admin) is refused every write with "Not allowed"; a runner of another project and of another company is "not found" on every tool, for `project_id` and for `company_id`; a company runner is not found by a write with `project_id`.
- **Same rules as the UI:** `external_runners` off → every tool refuses; `runner_type` / `integration_id` on update refused; a `coder` runner with another company's integration refused; `docker_socket` without `allow_privileged_mounts` refused with the schema message; a writable mount without acknowledgement refused; an unknown config key refused; duplicate name refused; `reuse_policy` the type does not take refused.
- **`add_runner_machine`:** returns the URL and no `token`; refused for `kubernetes`/`coder` and for a revoked runner; the response never contains a registration token (assert on the body).
- **State refusals:** disabling a revoked runner, revoking twice, checking a disabled runner give the sentences of §2.3/§2.5.
- **Destructive hints:** the three tools list `destructiveHint: true` in `tools/list`.
- **Meta:** `BuilderToolset.definitions` contains none; `catalog_groups` puts all thirteen under "Runners"; `INSTRUCTIONS` names the destructive three; `layering_test` passes (tools use `Runners::Interface` only).
- **Unit:** `Management.permitted_attributes` (type and integration only when creating), `transition`, `type_catalog` (plain keys, same data as `runner_types`).
- **Config keys later:** a test that stubs a `later: false` key in a copy of `ConfigSchema::KEYS` is not needed; instead, when 20f lands, its tests include one through `update_runner` (§2.7).

QA on staging, through the staging personal MCP server, as a user of ATC: Agent Test Company / QA Test Project, with the two required cases above.

## 7. Edge cases and risks

- **A project call can read company runners but not write them.** Intentional (UI parity). Errors say "not found in this project; a company runner is managed with `company_id`".
- **Config replacement.** `update_runner.config` replaces the stored config (as the form does). A client that sends a partial object drops the rest. The description says: read `get_runner` first, send the whole `config`. Same rule as the id lists in `INSTRUCTIONS`.
- **A changed `reuse_policy` retires idle environments** (`save_with_idle_environments`). Same through the tool; the description says so.
- **`check_runner` on a `coder` runner calls Coder.** Bounded by the adapter's own cache window; only a manager may call it.
- **Revoke ends sessions.** The three destructive tools end running sessions. Their descriptions say so; the hint and the instructions line make clients ask first. The server cannot force a client to ask.
- **Token reach.** A token issued without a sign-in method a company accepts gets `UnauthorizedError` from `find_project!` / `resolve_company!`, as every tool.
- **N+1.** `list_runners` loads `created_by`, `environments`, `integration` as the pages do (#1088 removed per-row queries in list tools; keep it).
- **`facts` content.** It is on the runner page for every project member already. If its content is judged too broad for an MCP client, drop it from `RunnerMachineDetailResource`; nothing else depends on it.
- **Tool count.** Twelve tools add schema weight to each client's context. The picker lets a user switch the group off; the descriptions are short.

## 8. Decisions and assumptions

| Decision | Source |
| --- | --- |
| Design first, implementation in the same task afterwards; `needs-second-review` added when implementation starts | Alex, 2026-12-11 |
| QA on staging as a user of ATC / QA Test Project; the two required cases | Alex, 2026-12-11 |
| Same policies and feature gate as the UI; project call writes only the project's own runners | task text; `RunnersPolicy` classes and both controllers |
| No token or install command over MCP; `add_runner_machine` returns the runner's page | task leaves it to the design; `INSTRUCTIONS` rule on secrets; `GetIntegrationSetupUrl` precedent. **Reviewer: check** |
| Exactly one of `project_id` / `company_id` on every runner tool | assumption: avoids creating a company runner by accident |
| `check_runner` exists although the UI has no button, authorized as `update?` | task text lists it; assumption on the policy. **Reviewer: check** |
| Runner tools excluded from the Aixle Builder | assumption; builder excludes other trust-boundary and secret tools (`EXCLUDED`) |
| `update_runner` refuses `runner_type` / `integration_id` explicitly | task: "fields that never change"; `Management.form_attributes` |
| Later config keys reach the tools through `ConfigSchema` data and the shared save path | task; `ConfigSchema` `later:`; `runner-host-mode.md` §3.1 |

## 9. Deferred

- **Returning the registration token over MCP**, behind an explicit argument, if users ask. It needs a decision on the transcript exposure; the setup URL covers the need now.
- **Runner tools for the Aixle Builder** (read-only ones such as `list_runners` would help it choose a `runner_id`). Needs `project_id` required and a decision on what the builder may know.
- **Row 20f and `external_runners_host`.** The host mode design says the flag hides only the UI. Over MCP this lets a user set `execution_mode: host` with the flag off. Whether the platform should refuse it is for 20f; the shared save path makes either answer possible without a change to the tools.
- **Machine-level health history, a runner's sessions list, usage numbers.** The task does not ask for them.
