---
project_name: 'aixle'
date: '2026-09-24'
status: 'complete'
optimized_for_llm: true
---

# Project Context for AI Agents

_Critical rules and patterns for implementing code in this project._

---

## Technology Stack

Versions are not listed here — read them from `.ruby-version`, `Gemfile.lock`,
`package.json` / `yarn.lock`, and `docker-compose.yml`.

**Core:**
- **Backend:** Ruby on Rails, Ruby (`.ruby-version`)
- **Frontend:** React 19, TypeScript
- **Bridge:** Inertia.js (`inertia_rails` + `@inertiajs/react`)
- **UI:** Mantine 9 (core, dates, form, hooks, modals, notifications) + Tabler Icons
- **Database:** PostgreSQL (citext, plpgsql)
- **Cache / Action Cable / Rack::Attack:** Redis
- **Background jobs:** Solid Queue (PostgreSQL)
- **Orchestration:** Temporal (temporalio gem)
- **Build:** Vite + vite-plugin-ruby

**Key Dependencies:**
- **Serialization:** Alba + Typelizer (auto-generated TS types)
- **Forms:** @mantine/form + Zod via `zod4Resolver` (mantine-form-zod-resolver); Inertia useForm for simple cases
- **Real-time:** `inertia_cable` gem over Action Cable; the frontend subscribes with its own `useInertiaCableStream` hook on `@rails/actioncable`
- **DnD:** @dnd-kit/core + @dnd-kit/sortable
- **Auth:** email + password (has_secure_password, no Devise), OmniAuth (Google, Microsoft), per-company OIDC (openid_connect), passkeys (webauthn), magic links, TOTP step-up (rotp), invitations, SCIM provisioning (scimitar); Pundit
- **Storage:** Shrine + AWS S3 + Uppy (frontend uploads)
- **Container (Docker):** docker-api
- **Container (K8s):** kubeclient + websocket (pod exec through `ContainerRuntime::ExecWebsocket`)
- **MCP:** mcp gem (official Ruby SDK)
- **Enums:** enumerize gem (NOT ActiveRecord enums)
- **State machines:** aasm gem
- **Pagination:** Pagy
- **Search/Filter:** Ransack
- **Monitoring:** Sentry (sentry-ruby, sentry-rails, @sentry/react)
- **Code editor:** CodeMirror (@uiw/react-codemirror)
- **Terminal:** xterm.js (@xterm/xterm)
- **Charts:** Recharts
- **Route helpers:** ts_routes gem → auto-generated `app/frontend/shared/routes.ts`

---

## Architecture Patterns

### Inertia Monolith (Server-Driven)

Rails controllers render React pages via Inertia. No client-side router — all navigation is server-routed.

```
Browser → Inertia Request → Rails Controller → render inertia: "Page", props: { ... } → React Page
```

### camelCase Conversion Pipeline

Frontend sends camelCase → Rails receives snake_case → Alba responds in camelCase.

| Layer | Mechanism | Direction |
|---|---|---|
| **Incoming params** | `ApplicationController#underscore_params` (`deep_transform_keys!(&:underscore)`) | camelCase → snake_case |
| **Inertia props** | `InertiaRails.config.prop_transformer` → `DeepKeyCamelizer` (`config/initializers/inertia.rb`) | snake_case → camelCase |
| **Alba resources** | `ApplicationResource` has `transform_keys :lower_camel` | snake_case → camelCase |
| **Typelizer types** | `properties_transformer` (`camelize(:lower)`) | snake_case → camelCase |

**CRITICAL:** `wrap_parameters false` is set on `Web::ApplicationController` and `Api::V1::ApplicationController`. Without it, Rails `ParamsWrapper` auto-adds an empty wrapper key that collides with the underscored camelCase key.

### Controller Hierarchy

```
ApplicationController (AuthConcern, allow_browser, underscore_params)
├── Web::ApplicationController (wrap_parameters false, inertia_share: flash, settings, features, current_user, projects, trial, marketplace)
│   ├── Web::Company::ApplicationController (Pundit, AuthorizationConcern, layout "inertia", require_auth,
│   │   │                                    require_active_membership!, dynamic_authorize!, deny_read_only_mutation!,
│   │   │                                    inertia_share: permissions)
│   │   └── Web::Company::Projects::ApplicationController (current_project, inertia_share: project, projectPermissions)
│   │       └── Feature controllers (boards, workflows, sessions, etc.)
│   ├── Web::SessionsController (login/logout, OmniAuth callback: Google, Microsoft)
│   ├── Web::InvitationsController (accept, decline, sign up)
│   ├── Web::ProfileController
│   └── Web::OnboardingController
└── Api::V1::ApplicationController (JSON, Pundit, PaginationConcern, CSRF-protected, authenticate_user!, dynamic_authorize!)
    ├── Api::V1::Internal::ApplicationController (no user session, no Pundit: ws_auth, usage_statistics, runner_relay)
    └── Api::V1::AssetsController (presign, upload)

Administrate::ApplicationController
└── Admin::ApplicationController (authenticate_admin!)

ActionController::API (no browser session; each authenticates its own caller)
├── MCPController (/mcp — a session key, a personal MCP token or an MCP OAuth access token)
├── MCPAuth:: (/mcp-oauth/token, /register, /revoke and /.well-known/oauth-* metadata)
├── Webhooks:: (GitHub, GitLab, Bitbucket Forge, Azure DevOps, Slack, Teams, Stripe, trackers, generic ingress — signature/secret verification)
└── Container callbacks: CloudCredentials, GitCredentials, AzureGitCredentials, AgentCredentialSync (per-session derived keys)
```

### Serialization: Alba Resources

Records reach Inertia props and JSON responses through Alba resources (`ApplicationResource` subclasses in `app/resources/`); Typelizer turns them into the TypeScript types.

```ruby
# ✅ Inertia page
render inertia: "Sessions/ShowPage", props: {
  session: -> { TerminalSessionResource.new(session).to_h }
}

# ✅ JSON API (same resource)
render json: TerminalSessionResource.new(session).to_h

# ❌ NEVER for a record — bypasses type generation
render inertia: "Page", props: { session: { id: session.id } }
```

### Shared Props (Auto-Injected)

`Web::ApplicationController` injects `flash`, `settings` and `features`, plus `current_user`, `projects`, `trial` and `marketplace` when signed in, via `inertia_share`.
`Web::Company::ApplicationController` adds `permissions`; `Web::Company::Projects::ApplicationController` adds `project` and `projectPermissions`.

Frontend reads these via `usePage().props` or typed `SharedProps`.

### Container Execution Framework

```
Temporal Workflow → PhaseActivity → ContainerService → Strategy → Runtime
```

**Key classes:**
- `ContainerService` — phase runner, calls `before_X`, `X`, `after_X` hooks
- `ContainerRuntime.build` — factory, returns Docker or Kubernetes runtime based on Settings; `ContainerRuntime.for_session` returns `RunnerRuntime` for a session on an external runner and `build`'s runtime for every other session
- `BaseStrategy` → `AgentBaseStrategy` → `AgentAuthStrategy` / `AgentSessionStrategy`
- `BaseStrategy` → `ToolStrategy` → `CustomToolStrategy` / `InternalToolStrategy`
- `BaseRuntime` → `DockerRuntime` / `KubernetesRuntime` / `RunnerRuntime`
- `BaseAdapter` → `ClaudeCodeAdapter` / `CursorCliAdapter` / `CodexAdapter` / `GeminiCliAdapter` / `AntigravityCliAdapter` / `GrokAdapter` / `KiroCliAdapter` / `CopilotCliAdapter` / `OpencodeAdapter`

**Phases:** `pull_image → create_container → start_container → exec → cleanup`

### Multi-tenancy & Scoping

Polymorphic `scope` used by: Agent, Tool, Workflow, MCPServer, Skill, Asset, ConfigItem, Repository. Each row belongs to one project, with three exceptions: Workflow can also be `System` (the platform's own), Asset (and Folder) can be company-wide, and platform code tools and internal MCP servers are platform-owned.

Pattern: `visible_for_project(project)` → the project's own rows, plus platform code tools, internal MCP servers or the company's assets. No name-level override; non-attachable meta/Builder tools are excluded via `user_attachable`. (`visible_for_company` exists only on Asset, the company's assets, and Tool, the platform code tools for project-less sessions.)

**Referencing another tenant's row by id.** `visible_for_project` / `visible_for_company` decide what a picker offers. Whether an id may be *stored* is a different question, answered by `TenantScope` (`app/services/tenant_scope.rb`, see its header): ownership only, no enabled/attachable filtering, and platform-owned rows (code tools, internal MCP servers) belong to every tenant.

- **Storing an id:** a record that stores the id of another row validates it with `TenantIdsValidator` (`app/validators/tenant_ids_validator.rb`): `validates :x, tenant_ids: { model: X, … }`. The same rule covers a single foreign key, an id array and an association collection.
  - Options: `project:` / `company:` name the record's methods that return its tenant (default: `project`, and that project's company); `lenient: true` lets an id of a deleted row through, for references that outlive their row; `error_on:` names the attribute that gets the error.
  - Validate only when the value can change. For a column (a foreign key or an id array), use `if: -> { new_record? || will_save_change_to_x? }`. An association collection (`has_and_belongs_to_many`) has no `will_save_change_to_<name>?` method, so validate it where the ids arrive instead, e.g. `on: :create` (`TerminalSession`).
  - Examples: `Repository#integration_id` (`project: :scope_project, error_on: :integration`), `WorkflowRun#input_asset_ids` and `#repository_ids` (with the change guard), `TriggerBinding#subject_column_id` (`error_on: :subject_column`), and the `TerminalSession` associations (`tools`, `skills`, `mcp_servers`, `repositories`, `input_assets`, `config_items`; `company: :company`, `on: :create`).
- **Reading an id back:** an id read from a JSON column, a stored id list or a tool argument is resolved through the tenant, `TenantScope.owned(X, project:).find_by(id: id)` / `.where(id: ids)`, never `X.find(id)` / `X.find_by(id:)`. A foreign id is then simply not found. Examples: `SessionContextService#tenant_owned`, `TriggerEngine#owned_asset_ids`, `WorkflowStepStrategy#inject_workflow_run_assets`, `Chat::SlackProvider` / `Chat::TeamsProvider`, `InternalTools::GetConfigItem`, `AzureDevopsContext`, `TerminalSession#available_tools`. The `Tenant/ScopedToolLookup` cop (`.rubocop/cops/tenant/scoped_tool_lookup.rb`) enforces this in `app/services/internal_tools` and `app/services/personal_tools` only; elsewhere the rule holds without a cop.
- **Which rows a tenant owns** is defined in one place, `TenantScope.owned`. A new model that can be referenced by id gets its rule there (the `case` raises `no tenant rule for …` otherwise), not in a model scope of its own. The exception is `Runner`, whose rule is the model's `Runner.of_tenant` (with `Runner#of_tenant?` for a loaded row); `TenantScope.owned(Runner)` and `Runner.visible_for_project` both call it, so it is still written once.
- **Database keys:** the database holds the company boundary too. Polymorphically scoped tables carry real `project_id` / `company_id` columns, kept in step with `scope_type` / `scope_id` by the `TenantColumns` concern, with foreign keys to projects and companies, a composite key `(project_id, company_id)` → `projects (id, company_id)` and a check that the columns agree with the scope pair (`AddTenantColumnsToScopedResources`). That migration also ties `repositories (integration_id, company_id)` to `integrations (id, company_id)`. A table that carries `company_id` directly gets the same composite keys for its project and its company-owned references (`CreateRunners`). A new scoped table follows the same pattern.

### Encrypted Fields

- `AgentCredential#config_data` — uses `encryptor.encrypt_and_sign` / `decrypt_and_verify`
- `Integration#credentials` — encrypted
- `ConfigItem#encrypted_value` — for secrets

**Important:** Always use setter (`config_data=`) to write, never write `encrypted_config_data` directly.

### TerminalSession State Machine

```
enqueue                 not_started → queued                      (admission queue)
start                   not_started | queued → running
mark_ready              not_started | running → ready
start_finishing         not_started | running | ready → finishing
finish                  finishing → finished
finish_without_request  not_started | queued | running | ready → finished   (the agent exited)
fail                    not_started | queued | running | ready | finishing → failed
fail_after_finish       finished → failed                         (output collection failed)
cancel                  not_started | queued | running | ready | finishing → cancelled
mark_suspended          running | ready | finishing → suspended   (Sessions::Suspension)
mark_restored           suspended → restored
expire_suspension       suspended → finished
expire_suspended_step   suspended → failed                        (a step's restore window closed)
```

Source of truth: `app/state_machines/terminal_session_state_machine.rb`.

`Sessions::Lifecycle` (`app/services/sessions/lifecycle.rb`) is the one owner of these moves: other code
calls its methods (`finish`, `fail`, `fail_if`, `cancel`, `finalize`, …) and does not fire an event or write
`state` itself. `Lifecycle.finalize` settles the final state from what the runtime reported, by the
(from, to) table in `docs/design/session-lifecycle.md` §3.4. Transition callbacks only
assign attributes (they persist with the state); anything that leaves the process, such as waking the
parent workflow run, waits for the commit (`ActiveRecord.after_all_transactions_commit`).

---

## Implementation Rules

### Ruby/Rails

- `# frozen_string_literal: true` — always
- Use `enumerize` gem for enums, never `ActiveRecord::Enum`
- Use `aasm` for state machines
- Factories via `factory_bot_rails`, not fixtures
- Mocks via `mocha`
- WebMock for HTTP stubs in tests
- Multi-tenancy: always filter by `company_id`
- Tenant references: a stored id of another row is validated with `tenant_ids: { model: X }` against `TenantScope.owned`, and an id read back is resolved through `TenantScope.owned` (see Multi-tenancy & Scoping)
- Config: read `Settings.*`, never `ENV[...]` in app code — every env var is aggregated in
  `config/settings.yml` (+ `config/settings/<env>.yml`). Exceptions are only things that load
  before Settings or outside the app process: `config/boot.rb`, `config/application.rb`,
  `config/puma.rb`, `config/environments/*.rb`, `config/database.yml`, the fail-fast presence
  checks in `config/initializers/required_env.rb`, boot kill-switch flags, and
  Dockerfile/compose/CI. A new env var lands in `settings.yml` + `.env.example` + deploy config
  in the same change.
- Authorization: Pundit policies for all resources, `BaseContext` / `ProjectContext` as policy context
- Serialization: Alba resources for all Inertia props and new JSON endpoints

### Inertia Rendering

```ruby
render inertia: "Projects/Board/BoardPage", props: {
  board: -> { BoardResource.new(board).to_h },
  heavy: InertiaRails.defer { expensive_query },
  cable_stream: -> { inertia_cable_stream(board) },
}
```

**CRITICAL: Lambda Wrapper Rule** — when a page has ANY `InertiaRails.defer` prop, ALL eager Hash/Array props MUST be wrapped in `-> { ... }`. Plain Hash values get corrupted during partial reloads (scalars filtered out, arrays leak through).

| Prop type | How to declare | Why |
|---|---|---|
| Eager data (Hash/Array) | `-> { Resource.new(r).to_h }` | Atomic filtering on partial reload |
| Deferred data | `InertiaRails.defer { ... }` | Already a Proc internally |
| Simple scalar (string/nil) | Plain value OK | Not recursively traversed |
| Always-included | `InertiaRails.always { ... }` | Already a Proc internally |

### Real-Time: Inertia Cable Only

All real-time updates go through the `inertia_cable` gem. No custom ActionCable channels, and no record data in a broadcast.

**Backend:** Model broadcasts → `broadcasts_to` / `broadcast_refresh_to(self)` on `after_commit` (a refresh signal: the page reloads its props). The session and run lists get id-only row updates (`InertiaCable.broadcast(stream, { type: "session_update", id: id })`) and fetch the row back through their own authorized endpoint.
**Controller:** Pass `cable_stream: -> { inertia_cable_stream(record) }` prop.
**Frontend:** `useInertiaCableStream(cableStream, { only: ['tasks', 'columns'], enabled: !!board })`.

### Data Loading: Props First

Always prefer Inertia props over client-side `fetch()`. Data flows from controller through props. Exception: mutations (POST/PATCH/DELETE) use `apiFetch` + `router.reload` after success.

### Frontend: TypeScript/React

- Strict mode always enabled
- Base URL: `./app/frontend`, path alias `@/*`
- Mantine 9 for all UI components — never raw HTML elements for buttons, inputs, layout
- CSS Modules (`.module.css`) for custom styles, Mantine CSS variables for theming
- `usePage<PageProps>().props` to read Inertia props
- Persistent layouts via `setPageLayout(Page, persistentProjectLayout)` (`pages/Projects/ProjectLayout.tsx`); other signed-in pages render inside `<AuthLayout>`
- Forms: `@mantine/form` + `zod4Resolver` (from `mantine-form-zod-resolver`; the project is on zod 4) + `router.patch/post` for submission
- Inertia `useForm` for simple login-style forms
- `apiFetch` (shared/lib/apiFetch.ts) for JSON mutations — sets CSRF, Accept: json, credentials: include
- Typelizer-generated types in `types/generated/` — run `rails typelizer:generate` after changing Alba resources
- Tabler Icons (`@tabler/icons-react`) — not Mantine icons

### Frontend: Component Structure

Folders group code by product area and by resource — not one folder per component:

```
pages/<Area>/<Feature>/          # e.g. pages/Projects/Board/
  BoardPage.tsx                  # the Inertia page component
  BoardPage.module.css           # its CSS Module
  BoardPage.test.tsx             # its Vitest + Testing Library test
  GateStatusChip.tsx             # a component only this page uses, as a sibling file
  useBoardDnd.ts                 # hooks and helpers the same way
layouts/AuthLayout.tsx           # the signed-in shell
shared/
  ui/                            # app chrome and small primitives (AppSidebar, PageShell, PageHeader, …)
  components/                    # components several pages use (AssetPicker, SessionNewForm, …)
  resources/<resource>/          # resource-centric UI (agents/, tools/, …), shared where company and project pages show the same resource (assets/, runners/)
  lib/, lib/hooks/               # utilities and hooks (apiFetch, formatDate, useInertiaCableStream, …)
  theme/, analytics/             # Mantine theme; chart helpers
types/generated/                 # Typelizer output — regenerate, never edit
```

Rules:
- **One component per file**, named after the component; its `.module.css` and `.test.tsx` share the basename and sit beside it. A component with several parts may get its own folder (`shared/components/SessionShowContent/`).
- **Import the file itself** (`shared/components/AssetPicker`). The only barrels are `shared/ui/index.ts` and `shared/ui/sessions/index.ts`.
- **Start next to the page.** A component or hook lives beside the page that uses it; when a second page needs it, move it to `shared/components/` (or to `shared/resources/<resource>/` when it belongs to one resource).
- **Import direction:** pages import from `shared`, `layouts` and `types`; `shared` does not import from `pages`.

**Enforcement:** `make fsd` runs [steiger](https://github.com/feature-sliced/steiger) against
`app/frontend` (config: `steiger.config.js`) and is part of `make fe_check` / `check_all`. The
config disables the vanilla-FSD rules that fight this loose interpretation (segmentless pages,
per-segment barrels, the `shared/components` segment name); the layer boundary rules (import
direction, cross-slice access, reserved names) stay on.

### Container Strategy Pattern

When adding a new strategy:
1. Inherit from `BaseStrategy` (or `AgentBaseStrategy` for agents)
2. Implement `resolve_image`, `before_create_container`
3. Override phase methods as needed
4. Register in `PhaseActivity#resolve_strategy` if new trigger type

When adding a new agent runtime:
1. Add it to `config/agent_runtimes.json` — the one list of runtimes. `CompanyMembership::AVAILABLE_AGENTS` is read from it (steps, sessions and the container strategy all validate against it), and so are CI's image matrix, `make build-agents`, `make pull-agents` and the frontend list. Fields and the full checklist: `docs/architecture/agent-runtime-registry.md`
2. Create adapter in `app/services/agents/`
3. Implement: `config_path`, `home_dir`, `auth_required_keys`, `generate_config`, `extract_credentials`
4. Register it in `AgentCredentialsService::ADAPTERS` and `ContainerStrategies::AgentBaseStrategy` (`AUTH_COMMANDS`, `SESSION_COMMANDS`)
5. Add its image directory `docker/<image>/`, taking the pin as `ARG CLI_VERSION` with no default
6. Document it in `docs/user-guide/runtimes.md` (and the portal copy) — `test/docs/documentation_drift_test.rb` fails until every runtime is there

The full touch-point list, frontend included, is in the Kiro CLI research report (`docs/planning-artifacts/research/technical-kiro-cli-as-a-platform-agent-runtime-research-2026-08-28.md`).

### Container Runtime

Runtime selected by `Settings.container_runtime` (`CONTAINER_RUNTIME`: `kubernetes` or `k8s` selects Kubernetes, anything else Docker). Docker is the local-development runtime; production runs Kubernetes.

Both runtimes' `exec` return `[stdout, stderr, exit_code]` with stdout and stderr as arrays of strings. Use `exec!` where "the container is gone" must not read as "the command failed": it raises `ContainerUnreachableError` instead of returning exit code 1, on Kubernetes for a pod it cannot reach and on Docker for a container the daemon does not know. A session on an external runner gets `ContainerRuntime::RunnerRuntime` instead (`ContainerRuntime.for_session`), which answers the same way.

---

## Testing

Read [docs/testing.md](../testing.md) before writing a test — it is the doctrine (what to test at which layer, the mocking rules, the blessed fakes). The helpers used most:

- **Request tests** (new controllers): `ActionDispatch::IntegrationTest` + `sign_in_as(user)` (`test/support/auth_helper.rb`, posts the real login form); `assert_inertia_page` / `assert_inertia_props` for Inertia pages (`require "inertia_rails/minitest"` is in `test/test_helper.rb`)
- **Legacy API controller tests:** `ActionController::TestCase` defaults to `format: :json`; `sign_in(user)` writes `session[:user_id]`; JSON body via `response.parsed_body` or `body` (a `Hashie::Mash`)
- **Admin tests:** `Admin::ActionControllerTestCase` defaults to `format: :html`
- **Container runtimes:** `stub_container_runtime` (`test/support/stub_support.rb`) injects `ContainerRuntime::FakeRuntime`
- **Temporal:** `TemporalHelper` (`mock_temporal_start`), `run_workflow`, `run_activity`
- **End to end:** Capybara + Cuprite in `test/system/`, SitePrism page objects in `test/system/pages/`
- The backend suite runs in parallel (one worker and database per core); never run two backend suites against the same Postgres at once

## Anti-Patterns

- **Never write `encrypted_config_data` directly** — always use `config_data=` setter
- **Never use plain Hash/Array props when defer props exist on the same page** — wrap in `-> { }`
- **Never use ActiveRecord enums** — use `enumerize`
- **Never use fixtures** — use factory_bot factories
- **Never use custom ActionCable channels** — use Inertia Cable (`broadcasts_to` / `broadcast_refresh_to`, or an id-only row update)
- **Never use client-side fetch for data that should be Inertia props** — data flows from controller
- **Never use `router.reload` for drawer open/close** — use `router.get` (updates URL)
- **Never use `update_column` without explicit `broadcast_refresh_to`** — bypasses after_commit
- **Never add a second UI kit, a client-side store, a client router, or another form library** — Mantine, Inertia props, Inertia routing, and Mantine Form cover them
- **Never use `as_json` or inline hashes for records in Inertia props** — use Alba resources; hand-built hashes bypass type generation
- **Never forget `company_id` filter** in multi-tenant queries
- **Never hand-write a tenant check for a stored id** (`validate :x_within_project`) — use `validates :x, tenant_ids: { model: X }`
- **Never repeat a `TenantScope` ownership rule in a model scope** — add the model to `TenantScope.owned`; `visible_for_*` is for pickers, not for validating references
- **Never resolve a stored or user-supplied id across every company** (`X.find(id)`, `X.find_by(id:)`) — use `TenantScope.owned(X, project:).find_by(id:)`
- **Never read `ENV[...]` from app code** — add the key to `config/settings.yml` and read `Settings.*` (pre-Settings boot files are the only exception)
- **Never skip `frozen_string_literal: true`** in Ruby files
- **Never use `new Date()` on Alba-serialized dates** — use `shared/lib/formatDate` helpers
- **Never change a record's state, or another column whose change has an owner, past that owner** (`update`, `update!`, `update_column(s)`, `update_all` or `state =` instead of the event or the owner's method) — see `docs/architecture/implementation-patterns.md` → Anti-Patterns
- **Never hand-build what a standard or a library already does** (formats, protocols, tokens, signatures, crypto, clients) — see `docs/architecture/implementation-patterns.md` → Anti-Patterns

---

## Key File Locations

```
app/
  controllers/
    web/                                # Inertia HTML app
      company/                          # Company-scoped (Pundit, auth required)
        projects/                       # Project-scoped (current_project, inertia_share project)
          boards_controller.rb          # Kanban board
          workflows_controller.rb       # Workflow CRUD
          sessions_controller.rb        # Terminal sessions
    api/v1/                             # JSON API
      internal/                         # ws_auth, usage_statistics, runner_relay
    admin/                              # Administrate panel
    webhooks/                           # GitHub, GitLab, Bitbucket Forge, Azure DevOps, Slack, Teams, Stripe, trackers, generic ingress
    concerns/                           # auth, authorization, pagination
    mcp_auth/                           # MCP OAuth authorization server (/mcp-oauth/*, /.well-known/oauth-*)
    mcp_controller.rb                   # /mcp — session keys, personal MCP tokens, MCP OAuth access tokens
  models/                               # ActiveRecord models
  resources/                            # Alba resources (ApplicationResource subclasses)
    application_resource.rb             # Base: Alba::Resource + Typelizer::DSL + transform_keys :lower_camel
  lib/deep_key_camelizer.rb             # Camelizes every Inertia prop (installed in config/initializers/inertia.rb)
  services/
    agents/                             # Agent adapters (per-agent logic)
    container_strategies/               # Strategy pattern (auth, session, tool)
    container_runtime/                  # Runtime implementations (docker, k8s, runner)
    container_runtime.rb                # Runtime factory
    container_service.rb                # Phase runner
    agent_credentials_service.rb        # Agent credential facade
    session_context_service.rb          # Session config injection
    temporal_service.rb                 # Temporal client
    internal_tools/                     # Session tools (board, workflow, Slack, Coder, Azure DevOps, …)
    personal_tools/                     # Personal MCP tools (also the Aixle Builder's tools)
    tools/                              # Tool registry, MCP request handlers, BuilderToolset
    context_builders/                   # Context assembly
  contexts/                             # Pundit policy contexts (BaseContext, ProjectContext)
  policies/                             # Pundit policies
  temporal/
    workflows/                          # Temporal workflows
    activities/                         # Temporal activities
    schedules.yml                       # Periodic sweeps and syncs
  frontend/
    entrypoints/
      application.tsx                   # createInertiaApp + MantineProvider + Sentry
    pages/                              # Route-mapped screens (slice-by-feature)
      Projects/                         # Board, Workflows, Sessions, Settings, etc.
      Company/                          # Members, Sessions, Settings, Assets, Analytics, Pages, Users, Workers
      Auth/                             # Login
      Profile/                          # User profile
      Onboarding/                       # Onboarding flow
    layouts/
      AuthLayout.tsx                    # Signed-in shell (sidebar, header, flash)
    shared/
      routes.ts                         # Auto-generated by ts_routes gem (app/frontend/shared/routes.ts)
      ui/                               # App chrome and primitives (AppSidebar, PageShell, PageHeader, …)
      ui/types.ts                       # SharedProps, SharedProject, SharedSettings
      components/                       # Cross-feature components
      resources/                        # Resource-centric UI (agents/, tools/, etc.)
      lib/
        apiFetch.ts                     # Fetch wrapper (CSRF, JSON, credentials)
        hooks/useInertiaCableStream.ts  # Cable stream hook
        sentry.ts                       # Sentry init
        formatDate.ts                   # Date formatting helpers
      theme/mantineTheme.ts             # Mantine theme config
    types/generated/                    # Typelizer output (auto-generated TS interfaces)

config/
  initializers/typelizer.rb             # Typelizer config (output_dir, camelCase)

test/
  integration/                          # Request tests (web/, api/, webhooks/, personal MCP, container callbacks)
  controllers/                          # Legacy API/Admin controller tests
  system/                               # Capybara + Cuprite end-to-end tests; pages/ holds SitePrism page objects
  docs/                                 # Documentation drift checks
  support/
    auth_helper.rb                      # sign_in, sign_out, sign_in_as
    stub_support.rb                     # stub_container_runtime → ContainerRuntime::FakeRuntime
    fakes/                              # Canonical fakes (runtime, GitHub, GitLab, Slack, Azure DevOps, …)
    upload_support.rb                   # File upload test helpers
  helpers/
    temporal_helper.rb                  # Temporal test helpers
  factories/                            # FactoryBot factories

docs/                                   # Architecture & design docs (see docs/index.md)
  architecture/                         # Architecture decisions
  design/                               # System design docs (workflows, tools, sessions, BMAD)
  project/                              # Project overview + this LLM context file
  research/                             # Technical research + design docs
  specs/                                # Feature specs (frozen-intent format)
  strategy/                             # Business/open-source strategy docs
```

---

## Key Terminology

| Term | Meaning | DB column | Examples |
|------|---------|-----------|----------|
| **Agent Runtime** | Which AI agent CLI to use | `workflow_runs.agent_runtime`, `terminal_sessions.agent_type` | `claude_code`, `cursor_cli`, `codex`, `gemini_cli`, `antigravity_cli`, `grok`, `kiro_cli`, `copilot_cli`, `opencode` |
| **Container Runtime** | Infrastructure that runs containers | `ContainerRuntime.for_session` (code-level) | Docker (local development), Kubernetes (production), an external runner (`RunnerRuntime`) |
| **Internal Tool** | Platform tool defined in code (`Tools::Registry`), runs in-process | `tools.source = 'code'`, `execution_mode = 'app'` | `list_sub_steps`, `chat_post_message`, `board_*`, `coder_*` |
| **Plumbing Tool** | Internal tool a session needs to work, served without an attachment through a code-only `inject_when` rule. Six exist; every other tool must be attached ([design](../design/tool-attachment.md)) | `Tools::Registry` `inject_when` (no DB column) | `list_sub_steps`, `mark_sub_step`, `finish_session`, `fail_session`, `read_tool_result`, `get_config_item` |
| **Builder Tool** | Personal MCP tools served inside an Aixle Builder session, pinned to its project and run as its user | `Tools::BuilderToolset` (no rows) | `create_workflow`, `create_workflow_trigger`, `validate_workflow` |
| **Custom Tool** | User-created tool in Docker container | `tools.source = 'db'`, `execution_mode = 'container'` | Project-scoped |
| **Alba Resource** | Serializer for Inertia props + JSON | `app/resources/` | `BoardTaskResource`, `ProjectResource` |
| **Inertia Cable** | Real-time prop refresh via ActionCable | `broadcasts_to` / `broadcast_refresh_to` | Board live updates |
| **Shared Props** | Auto-injected Inertia props | `inertia_share` | `current_user`, `projects`, `flash`, `settings`, `permissions`, `project` |

### Tool visibility rules
- **Only plumbing is automatic.** Code-only `inject_when` rules in `Tools::Registry` serve six tools: `finish_session`, `fail_session`, `list_sub_steps`, `mark_sub_step` to every session, `read_tool_result` when a container tool is attached, `get_config_item` when a config item is attached. Every other tool (`board_*`, `chat_*`, `coder_*`, `azure_devops_*`, `tracker_*`, `share_asset`, `promote_asset`, `refresh_github_token`) is served only when the workflow, the step or the session attached it. A connected integration, an attached repository or a tracker trigger grants no tool (`docs/design/tool-attachment.md`)
- **Other internal tools** (e.g. `session_list`, `session_log`, `github_user_token`) appear only when explicitly added to `session.tools`
- **Integration-gated tools** (`requires_integration`) are hidden until the integration is connected; the integration does not attach them
- **Custom tools** come from the attached tools only; there is no project-level fallback
- **Picker visibility** is `Tool.visible_for_project` / `visible_for_company` — non-attachable tools (`user_attachable: false`) are excluded
- **Builder sessions** additionally get `Tools::BuilderToolset`: the personal MCP tools that take a `project_id`, served by the session's own MCP endpoint with `project_id` filled in and every lookup pinned to the session's project

