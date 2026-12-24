# Implementation Patterns & Consistency Rules

---

## Naming Conventions

### Database
- **Tables:** snake_case, plural — `users`, `terminal_sessions`, `config_items`
- **Columns:** snake_case — `user_id`, `created_at`, `scope_type`
- **Foreign keys:** `{table}_id` — `user_id`, `project_id`
- **Polymorphic:** `scope_type` + `scope_id` (not `{model}_type`)
- **JSONB columns:** snake_case — `metadata`, `session_config`, `settings`
- **Array columns:** plural — `models`, `tags`, `selected_agents`

### API and Web routes
- **Endpoints:** plural resources — `/api/v1/terminal_sessions`, `/api/v1/projects/:project_id/workflows/:id`
- **Nested:** under the project that owns them — `/api/v1/projects/:project_id/tasks/:task_id/comments`
- **Custom actions:** member/collection routes — `POST /api/v1/terminal_sessions/:id/finish`, `PATCH .../tasks/:id/move`
- **Query params:** snake_case — `params[:q]` for Ransack search
- **Web routes follow the same rules** (Inertia pages and their form posts): `resources`, nested under the record that owns them, custom actions as member or collection routes.
- **A record that belongs to another one is a nested `resources`**, with its custom actions as member routes on it, and its own controller. Never a hand-written path with the record's id inside the parent's `member` block.
  - Right: `resources :runners do resources :machines, only: [] do post :revoke, on: :member end end` → `Runners::MachinesController#revoke`.
  - Wrong: `resources :runners do member do post "machines/:machine_id/revoke" end end`.

### Code

| Context | Convention | Example |
|---------|-----------|---------|
| Ruby classes | PascalCase | `ContainerService`, `AgentAuthStrategy` |
| Ruby methods/vars | snake_case | `pull_image`, `container_id` |
| Ruby constants | UPPER_SNAKE_CASE | `HEALTH_CHECK_TIMEOUT` |
| TS components | PascalCase files | `UserCard.tsx`, `SessionLauncher.tsx` |
| TS functions/vars | camelCase | `getUserData()`, `sessionId` |
| TS constants | UPPER_SNAKE_CASE | `API_BASE_URL` |

### Field Naming
- **State columns:** an AASM machine keeps its state in `state` (or `<name>_state`, as `onboarding_state` and `subscription_state`), not `status`. The one exception is `Runner`, whose machine runs on `runners.status` (with `status_reason`). The `enumerize` columns named `status` (`Integration`, `Gate`, `ProjectTracker`, …) are not state machines
- **Enums:** via `enumerize` gem, never `ActiveRecord::Enum`
- **Encrypted:** `encrypted_config_data` (column), `config_data` (accessor)

---

## API Controller Patterns

### Actions render resources explicitly

Each action finds its record inside the request's scope, lets `dynamic_authorize!` check
it, and renders an Alba resource (`app/resources/`) itself, with an explicit status.

```ruby
# app/controllers/api/v1/projects/board/tasks_controller.rb
def show
  task = current_board.board_tasks.find(params[:id])
  render json: BoardTaskResource.new(task).to_h
end

def create
  task = TaskService.create(board: current_board, params: task_params, actor: current_user)
  if task.persisted?
    render json: BoardTaskResource.new(task).to_h, status: :created
  else
    render json: { errors: task.errors.full_messages }, status: :unprocessable_entity
  end
end
```

### Controller Hierarchy

API tree (no `Api::V1::Company::ApplicationController` layer):

```ruby
ApplicationController                    # AuthConcern, allow_browser, underscore_params
  Api::V1::ApplicationController         # JSON API, pagination, rescue_from, dynamic_authorize!
    Api::V1::Company::AssetsController   # inherits directly; uses the company its path names
    Api::V1::Projects::ApplicationController  # current_project
```

`dynamic_authorize!` is a `before_action` in `Api::V1::ApplicationController` (applies to the whole api/v1 tree). Company controllers inherit directly from it and use AuthConcern's `current_company` — the company the path names (`/api/v1/company/:company_slug/…`), validated against active memberships on every request; a slug the user cannot enter is answered 404 (`refuse_company_out_of_reach`). The SPA's generated route helpers fill the slug from the tab's own URL (`shared/lib/currentCompanySlug.ts`), so never re-resolve the company (for example to the session's last company or the first membership): a multi-company user would write into a company other than the one on screen. `current_project` lives in `Api::V1::Projects::ApplicationController`.

The **Web** namespace has its own base-controller chain:

```ruby
Web::ApplicationController
  Web::Company::ApplicationController           # current_company
    Web::Company::Projects::ApplicationController  # current_project
```

### Dynamic Authorization (AuthorizationConcern)

Authorization is automatic via `dynamic_authorize!`:
1. Controller name → Policy class: `Api::V1::Company::AssetsController` → `Api::V1::Company::AssetsPolicy`
2. Action name → policy method: `index` → `index?`, `create` → `create?`
3. `policy_record` is overridable per controller

### Response Formats

What the controllers return — no envelope around the resource:

- **Single record:** the resource's hash itself — `render json: XResource.new(record).to_h`.
- **Lists:** a bare array of resource hashes. A list that pages says so in headers
  (`X-Total-Count` on the board's task lists), not in a wrapper object. A few endpoints return
  a named key because they carry more than one thing (`{ triggers: [...] }`, `{ sessions: [...] }`).
- **Errors:** `{ code, message, details? }`, rendered by `render_json_error` and
  `render_record_errors` (`app/controllers/concerns/json_error_rendering.rb`): `code` is a stable
  word to branch on, `message` is for a person, `details` is data. Never `error` or `errors`:
  the `Api/ErrorBodyShape` cop refuses such a body in `app/controllers`. The codes are listed in
  `docs/reference/api.md`, "Errors", and a code `/api/v1` sends that is missing there fails
  `DocumentationDriftTest`. The exceptions keep the format their
  clients already parse: `/mcp` (JSON-RPC), the MCP OAuth endpoints (RFC 6749 and 7591), the
  runner gateway `/runner/v1` and `/api/client/v1` (both `{ error: code, message }`).
- **Keys** are camelCase on the wire: Alba resources camelize their own keys.
- **A resource mirrors its model.** Serialize a record's columns with `attributes`, so Typelizer infers the TypeScript types from the schema. Write `typelize` by hand only for a computed attribute. Do not reshape stored rows into another structure for the frontend and back: the frontend works with the rows as stored, and a write sends the row's own fields. Example: `TaskBudgetResource` and `TaskBudgetDefaultResource` (task budgets, `docs/design/task-budgets.md` §5).
- **The API carries values; the frontend builds the text.** Labels, units and formatted amounts are built on the frontend with the shared formatters, so they can be translated in one place. The server builds text only for what it writes itself: system comments, notifications, tool errors. Example: a task budget's card and editor build "QA time: 25m / 30m" from the rows; the server writes only the refusal of a run.

### Key Principles
- `Ransack` — filtering: `Model.ransack(params[:q]).result`
- `paginate` — via PaginationConcern (pagy); `inertia_scroll` for Inertia infinite scroll
- No `before_action :set_resource` — find the record inline, inside the request's scope
- `@variable ||=` — memoization within request

---

## Structure Patterns

### Backend (Rails)
- **Services:** `app/services/` — all business logic
- **API clients:** the library for that API (`octokit`, `gitlab`), used from the provider's service in `app/services/<provider>/`; our own client under `app/services/<provider>/` only when no library we use covers the API
- **Strategies:** `app/services/container_strategies/` — Strategy pattern for container types
- **Runtimes:** `app/services/container_runtime/` — Runtime abstraction for Docker, Kubernetes and external runners (`RunnerRuntime`)
- **Adapters:** `app/services/agents/` — per-agent credential/config logic
- **Concerns:** `app/controllers/concerns/`, `app/models/concerns/`
- **State machines:** `app/state_machines/` — AASM definitions
- **Temporal:** `app/temporal/workflows/`, `app/temporal/activities/`

### Frontend (Inertia + React)
- **Pages:** `app/frontend/pages/` — Inertia page components grouped by product area (server-driven routing); a page's private components and hooks sit next to it
- **Layouts:** `app/frontend/layouts/` — `AuthLayout`, the signed-in shell
- **Shared:** `app/frontend/shared/` — `ui`, `components`, `resources`, `lib`, `theme`, `analytics`, generated `routes.ts`
- **Co-located tests:** `*.test.tsx` next to component
- **API:** `shared/lib/apiFetch.ts` — `fetch` wrapper (CSRF + JSON); most data arrives via Inertia props

### Test Organization
- **Mirrors app structure:** `test/controllers/`, `test/services/`, `test/models/`
- **Factories:** `test/factories/` — FactoryBot with sequences, traits
- **Support:** `test/support/` — shared helpers (auth, stubs, uploads)
- **Integration:** `test/integration/` — cross-cutting tests

### Tests for a Reported Bug
- **A reported bug.** A fix for a bug that QA or a review found starts with a test that repeats the reported scenario: the same initial state and the same steps. The test fails on the current code, and the fix makes it pass. A test written only after the fix, or one that checks a nearby case, does not show that the reported scenario is fixed.
- **A race or another concurrency bug.** The test runs the concurrent operations for real, for example threads released together by a barrier, from the same initial state as the report. A sequential test does not count. Example: QA reproduced a race on the first concurrent write to a record that did not exist yet. A first fix passed deployment, and the next QA round hit the same race, because no test had run two writers at once from that empty state.
- **A scenario no test can repeat.** If it exists only on staging or depends on an external service, the pull request says so and why.

---

## Process Patterns

### State Machines (AASM)
- Located in `app/state_machines/`
- `StateEventConcern` auto-generates `{column}_event=` setters for API use
- Frontend sends: `{ onboardingStateEvent: "go_next" }` (underscored to `onboarding_state_event` on arrival) — setter triggers AASM event
- Active machines:
  - **User:** `state` (active/pending/suspended/archived)
  - **CompanyMembership:** `state` (invited/active/suspended/revoked), `onboarding_state` (step1→step2→completed)
  - **Company:** `state` (active/suspended/archived)
  - **TerminalSession:** `state` (not_started/queued/running/ready/finishing/finished/failed/cancelled/suspended/restored)
  - **WorkflowRun:** `state` (pending/running/paused/completed/failed/cancelled)
  - **Runner:** `status` (pending/connected/degraded/unreachable/disabled/revoked)
  - **RunnerEnvironment:** `state` (registered/provisioning/booting/idle/failed/tearing_down/gone)
  - **MarketplaceLicense:** `subscription_state` (pending/active/ending/ended)
- **`TerminalSession`'s state is owned by `Sessions::Lifecycle`** (`app/services/sessions/lifecycle.rb`). It is the only code that fires the machine's state events, through `transition!`, and it sends what a move sets off (wake the parent run, the relay's `session_ended`) after the commit. The machine's callbacks only assign columns. AASM's `no_direct_assignment: true` makes `state =` and `update!(state: ...)` raise, and `test/services/sessions/lifecycle_ownership_test.rb` fails on an event fired elsewhere. A test that needs a session in a state uses `put_session_in_state!` or the factory's `state:`.
- **A state changes only through its events.** Other code does not write `state` with `update` or `state =`; a move the machine lacks is added to the machine (see Anti-Patterns → change a record's state, or another column whose change has an owner, past that owner)

### Model Predicates

What a model's state, type or columns mean is decided in the model. Other code asks the model and doesn't compare its attributes with literals or with its constants.

- **Record predicate:** one question about one record, named for its meaning: `session.ended?` rather than `TerminalSession::TERMINAL_STATES.include?(session.state)`, `machine.busy?` rather than `machine.current_session_id.present?`, `session.workflow_step?` rather than `session.session_type == "workflow_step"`.
- **Class predicate:** the same question for a raw value, where there is no record at hand (a plucked column, a value from a payload): `TerminalSession.ended_state?(state)`. The record predicate calls it, so the meaning is written once.
- **Query:** the same meaning as a named scope (`TerminalSession.not_ended`, `RunnerEnvironment.holding_session`), as the query rule in Anti-Patterns says. The scope and the predicates read one constant.
- **Constants** such as `TERMINAL_STATES` and `LAUNCHED_STATES` are the model's detail: its predicates and scopes read them, and other code calls those.
- **Already named:** a generated predicate is used as it is, not wrapped: `session.failed?` (AASM), `runner.manual?` (enumerize `predicates: true`).
- **Naming:** name the meaning, not the mechanism (`busy?`, not `current_session_id_present?`). Don't take a name that Rails or our libraries generate: the new method silently replaces the generated one, often with a different meaning.
  - AASM: `<state>?` for every state and `may_<event>?` for every event. `TerminalSession#running?` means the state is `running`, so "ready or finishing" needs a name of its own (`launched?`).
  - enumerize with `predicates: true`: `<value>?` for every value.
  - ActiveRecord: `<column>?` for every column, `<column>_changed?`, `saved_change_to_<column>?`, `will_save_change_to_<column>?`, `new_record?`, `persisted?`, `destroyed?`, `valid?`.
  - Ruby and ActiveSupport: `nil?`, `present?`, `blank?`, `in?`, `frozen?`.

  Before adding a predicate, check that `Model.new.respond_to?(:name?)` is false. Also check that an existing predicate with a close name doesn't mean a different set: `TerminalSession#active?` leaves out `finishing`, so it doesn't mean "not ended" (`ended?`).

### Polymorphic Scoping
- Agent, Tool, Workflow, MCPServer, Skill, Asset, ConfigItem, Repository
- `scope_type` + `scope_id` → `Project` for all of them, with three exceptions: Workflow can be `System` (the platform's own), Asset (and Folder) can be `Company`, and platform code tools and internal MCP servers are platform-owned
- `visible_for_project(project)` → the project's own rows, plus platform code tools, internal MCP servers or the company's assets (no name override)
- `visible_for_company(company)` → Asset (the company's assets) and Tool (platform code tools, for project-less sessions) only
- `for_project(project)` / `for_company(company)` → a single scope only (`for_company` on Asset and Folder)
- These scopes decide what a **picker** offers. Whether an id may be **referenced** is decided by `TenantScope` — a different question (see Tenant References)

### Tenant References
- **Storing an id:** a record that stores the id of another row validates it with `TenantIdsValidator` (`app/validators/tenant_ids_validator.rb`) — one rule for a single foreign key, an id array and an association collection:
  ```ruby
  validates :x, tenant_ids: { model: X }, if: -> { new_record? || will_save_change_to_x? }
  ```
  - `project:` / `company:` → the record's methods that return its tenant (default: `project`, and that project's company)
  - `lenient: true` → an id of a deleted row passes, for references that outlive their row
  - `error_on:` → the attribute that gets the error
  - Validate only when the value can change. For a column (a foreign key or an id array), use the `if:` above. For an association collection (`has_and_belongs_to_many`), which has no `will_save_change_to_<name>?` method, validate where the ids arrive instead, e.g. `on: :create` (`TerminalSession`)
- **Examples:** `Repository#integration_id` (`project: :scope_project, error_on: :integration`), `WorkflowRun#input_asset_ids` / `#repository_ids` (with the change guard), `TriggerBinding#subject_column_id` (`error_on: :subject_column`), the `TerminalSession` associations (`company: :company, on: :create`)
- **Reading an id back:** an id read from a JSON column, a stored id list or a tool argument is resolved through the tenant, `TenantScope.owned(X, project:).find_by(id: id)` / `.where(id: ids)`, never `X.find(id)` / `X.find_by(id:)`, so a foreign id is not found. Examples: `SessionContextService#tenant_owned`, `TriggerEngine#owned_asset_ids`, `WorkflowStepStrategy#inject_workflow_run_assets`, `Chat::SlackProvider` / `Chat::TeamsProvider`, `InternalTools::GetConfigItem`, `AzureDevopsContext`, `TerminalSession#available_tools`. The `Tenant/ScopedToolLookup` cop enforces it in `app/services/internal_tools` and `app/services/personal_tools` only
- **Ownership** is defined in one place: `TenantScope.owned` (`app/services/tenant_scope.rb`). Ownership only, no enabled/attachable filtering; platform-owned rows (code tools, internal MCP servers) belong to every tenant. A new model that can be referenced gets its rule there (otherwise `owned` raises `no tenant rule for …`), not in a model scope of its own
- **Database keys:** polymorphically scoped tables carry real `project_id` / `company_id` columns, kept in step with the scope pair by `TenantColumns`, with foreign keys, a composite key `(project_id, company_id)` → `projects (id, company_id)` and a check against the scope pair (`AddTenantColumnsToScopedResources`, which also ties `repositories (integration_id, company_id)` to `integrations (id, company_id)`). A table that carries `company_id` directly gets the same composite keys (`CreateRunners`). The company boundary holds in the database itself; a new scoped table follows the same pattern

### Encrypted Fields
- `AgentCredential#config_data` — via `ActiveSupport::MessageEncryptor`
- `Integration#credentials` — encrypted
- `ConfigItem#encrypted_value` — for secrets
- **Rule:** Always use setter (`config_data=`), never write `encrypted_config_data` directly

### Case Conversion (Frontend ↔ Backend)
- **Server-side, not client-side.** Alba `transform_keys :lower_camel` in `ApplicationResource` camelizes serialized JSON; `DeepKeyCamelizer`, installed as Inertia's `prop_transformer` in `config/initializers/inertia.rb`, camelizes all Inertia props; `ApplicationController#underscore_params` underscores incoming params
- **TS types:** Typelizer generates camelCase interfaces (`config/initializers/typelizer.rb`)
- **Rule:** Ruby stays snake_case; TS interfaces are always camelCase

### Configuration & Environment Variables

- **One aggregation point.** Every environment variable is declared in `config/settings.yml`
  (ERB: `<%= ENV['X'] || default %>`), grouped by domain, with per-environment overrides in
  `config/settings/<env>.yml`. App code reads `Settings.temporal.task_queue`, never
  `ENV["TEMPORAL_TASK_QUEUE"]`.
- **Why:** one inventory of what a deploy needs, defaults visible next to the key, no `ENV` typo
  silently becoming `nil` inside a service, and tests stub one config object instead of mutating
  process state.
- **Exceptions** (things loading before Settings or outside the app process): `config/boot.rb`,
  `config/application.rb`, `config/puma.rb`, `config/environments/*.rb`, `config/database.yml`,
  the production fail-fast checks in `config/initializers/required_env.rb`, boot-time
  kill-switch flags (e.g. `AIXLE_TOOLS_RECONCILE_ON_BOOT`), and Dockerfile / docker-compose /
  CI config. Each raw `ENV` read outside those carries a comment saying why.
- **Adding a var** means: `config/settings.yml` + `.env.example` + deploy config, in the same
  change. A var referenced only from code is invisible to whoever deploys it.
- Reviewer's grep: `grep -rnE "ENV\[|ENV\.fetch" app` stays empty — today its only hit is a false
  positive on the `BEDROCK_MODEL_ENV` constant. `RAILS_MAX_THREADS` now arrives as
  `Settings.temporal.worker_max_threads` (Temporal activity slots + the worker's DB pool in
  `bin/temporal_worker`, which runs after `config/environment`).

### Error Handling
- **A service takes named parameters, never the request, its body or its headers,** so another service, a CLI command or a controller can call it. E.g. `Runners::Core::Registration.register!(credential, name:, os:, arch:, facts:, auto_update:, runner_version:, protocol_version:)` and `Runners::Infrastructure::Operations::Queue.record_result!(operation, status:, exit_code:, stdout:, stderr:, data:, error:)`.
- **The controller turns the request into parameters.** It checks the headers (their presence, their form, and a rule on a header's value such as the runner gateway's version over 255 characters or below `min_version`), authentication, and the body's shape against its schema (`Runners::Infrastructure::Gateway::ProtocolSchema.valid?`), and refuses itself when one fails. It then maps the body to the service's parameters, defaults included.
- **The service makes the domain checks and raises a named error.** Examples: `WorkflowAggregateSave::Invalid`, `Chat::ConnectCodes::Refused`, `Templates::Package` (checks `template.yaml` against its schema itself), and the runner gateway's `Runners::Infrastructure::Credentials::Refused` (e.g. `runner_revoked`, or `invalid_registration` for a machine whose validations fail).
- **The controller maps a service's named error to a status,** through `rescue_from` (the runner gateway's `Runners::Infrastructure::Credentials::Refused` → `REFUSAL_STATUS`, whose codes the controllers' own refusals use too; `WorkflowAggregateSave::Invalid` in `workflows/application_controller.rb`; the provider errors in the controllers under `web/company/projects/integrations/`) or a `rescue` in the action (`chat_connect_codes_controller.rb`).
- **Controllers:** `rescue_from` in the base controllers — `Api::V1::ApplicationController` (JSON 403, 404, and 422 for invalid records and CSRF failures) and `Web::Company::ApplicationController` (Pundit refusals)
- **Services:** custom exceptions → `Temporalio::Error::ApplicationError`
- **Temporal:** `TemporalExceptions.wrap(error, retryable:, benign:)`
- **Frontend:** `apiFetch` response checks + Mantine notifications for toasts
- **A broadcast whose loss is acceptable goes through `BestEffortBroadcast.call(channel, context:) { message }`,** which publishes on Action Cable's pub/sub and logs and swallows a failure. Don't write `pubsub.broadcast` with a `rescue` again (`Runners::Infrastructure::Operations::Queue#wake`, `#announce` and `Runners::Infrastructure::Relay::Signals` use it). Deferring until the commit stays `ActiveRecord.after_all_transactions_commit` at the caller, except in the runner services, where the method that ran the transaction publishes as its next statement after it (`docs/design/agent-runtimes/runner-layers.md` §7.1).

### Logging
- **Backend:** Lograge (structured JSON) + Sentry (error tracking)
- **Frontend:** Sentry (`shared/lib/sentry.ts`), initialized before the app mounts

---

## Anti-Patterns

- **Never** use `ActiveRecord::Enum` → use `enumerize`
- **Never** use fixtures → use FactoryBot factories
- **Never** hardcode values in factories → use sequences
- **Never** write `encrypted_config_data` directly → use `config_data=` setter
- **Never** mix camelCase/snake_case in same context
- **Never** forget `company_id` filter in multi-tenant queries
- **Never** hand-write a tenant check for a stored id (`validate :x_within_project`) → use `validates :x, tenant_ids: { model: X }`
- **Never** repeat a `TenantScope` ownership rule in a model scope → add the model to `TenantScope.owned`; `visible_for_*` is for pickers, not for validating references
- **Never** resolve a stored or user-supplied id across every company (`X.find(id)`, `X.find_by(id:)`) → use `TenantScope.owned(X, project:).find_by(id:)`
- **Never** do IO, call a service or reach a higher layer from a model validation → a validation may read the model's own associations, query for uniqueness and call pure data and rule code (e.g. `Runners::Infrastructure::ConfigSchema`); a check that needs an external call belongs in a service or a health check (DESIGN.md §5.1 of agent-runtimes)
- **Never** skip `# frozen_string_literal: true`
- **Never** create `before_action :set_resource` → find inline
- **Never** stub Mocha `.returns` with a block for dynamic fake objects → use `Object.new` + `define_singleton_method`
- **Never** use global loading states → track loading per request (local state around `apiFetch`)
- **Never** validate only on submit → use on blur + on submit
- **Never** put business logic in a controller (queries beyond finding the record in the request's scope, building domain rows, find-or-create with race handling, defaults) → a service with named parameters; the controller turns the request into parameters, calls it and renders (see Structure Patterns → Services and Error Handling)
- **Never** accept lenient input at an interface (`ActiveModel::Type::Boolean.new.cast`, `"true"`/`1` taken as a boolean, a value of the wrong type ignored) → strict types: a wrong type is refused, and there is one definition. JSON that another machine sends (the runner gateway, the relay's internal API) is validated with a JSON Schema through `Runners::Infrastructure::Gateway::ProtocolSchema`; forms and writes to models use Strong Parameters. A service never receives `params` or a request body: the controller permits the fields with Strong Parameters (`params.expect`) and passes named arguments, keys outside the permitted fields are dropped, and the model checks the types (`numericality: { only_integer: true }`; a boolean refused as sent when a cast would make `"yes"` true).
- **Never** keep state in an object that doesn't own it → ask whose the state is and how long it lives. An object keeps only what is its own for its whole life: configuration, clients, values memoized for that life (`@project ||=` in a controller, which lives for one request). What belongs to one call, one record or one run (a request, a session, a task) goes in as an argument and comes back as a result, or is stored on that record. Instance variables that accumulate across calls, `Thread.current`, globals and class-level mutable state are the usual signs of state in the wrong place
- **Never** give a reader side effects → a method that returns state doesn't reset or change it
- **Never** check a capability with `respond_to?` on an object behind an abstraction (`ContainerRuntime::BaseRuntime`, the strategies, the agent adapters) → declare the method on the base with a default, as `list_session_resources` is `[]` on a runner
- **Never** pass data back through an argument (a collector array or hash the caller passed in, an object the caller reads afterwards) → return it, and let the caller combine the results. A method changes an argument only when changing it is what the method is for, and its name says so
- **Never** make one decision at several call sites → one factory or polymorphism (`ContainerRuntime.for_session`)
- **Never** write a query with a domain meaning at its call site → name it as a scope on the model it returns (a class method for a single record), and compose named scopes where it's used. A query has a domain meaning when it can be named (a person's live GitHub connection, a session's secret accesses, the projects of a company a person can reach), when it is needed in more than one place, or when it reaches into a column's structure (JSON paths, raw SQL). A lookup by id or by one plain attribute inside the request's scope stays inline. Ownership is still `TenantScope.owned`, never a model scope
- **Never** compute a model's derived value outside the model and hand it to a serializer (`params: { states: … }`, a precomputed map) → a model method, serialized as an attribute; add `includes` (a scoped association where the full one would load too much) to avoid extra queries
- **Never** decide what a model's state, type or columns mean outside the model (`session.state.in?(%w[ready finishing])`, `TerminalSession::TERMINAL_STATES.exclude?(state)`, `machine.current_session_id.present?`, `session.session_type == "workflow_step"`) → a predicate on the model that names the meaning, and a class method for a raw value; the model's constants stay behind them (see Process Patterns → Model Predicates)
- **Never** make an HTTP request in a domain service (`Net::HTTP`, Faraday, HTTParty, a request built on `SafeHttp.http_for`, an API path written out, a status code read) → a client for that API makes the request; the service calls the client's named methods and maps the client's errors to its own named errors
- **Never** build our own format, protocol, token, signature, parser, serializer, multiplexer or client before looking for a standard and a library that implements it → look first among the project's dependencies (`Gemfile`, `package.json`, the Go modules `runner/` and `runner-relay/`), then for a well-maintained library; use it unless it can't do the job. When we still build our own, the design compares it with the standard and the libraries considered and says why; with no design, the PR does. The rule applies to every language in the repository. Examples: JWT for signed tokens (`jwt` gem in Rails, `golang-jwt/jwt/v5` in the Go modules); the API-client rule below; our own relay multiplexer, kept on evidence after comparing smux, yamux and SSH channels (`docs/design/agent-runtimes/runner-relay.md` §5.7)
- **Never** hand-write security-sensitive code (tokens, signatures, cryptography) when a vetted library exists → use the library and pin the algorithm explicitly (e.g. `HS256`), never take it from the input
- **Never** hand-write a client for an API that a library we already use covers (a specific case of the two rules above) → before writing HTTP code, look in the `Gemfile` for a library for that API (`octokit`, `gitlab`) and use it. If the library lacks a call, use its generic request method for that call. Write our own client only when the library can't do the job, and say why in the PR. OAuth token exchange, refresh and revocation go through the OAuth engine, not through a provider's service; the OAuth engine (`Oauth::TokenService`) is the client for these calls. Examples: `Github::UserTokenService` on Octokit, `Gitlab::TokenService` on the `gitlab` gem, `Oauth::TokenService` for the OAuth calls
- **Never** change a record's state, or another column whose change has an owner, past that owner (`update`, `update!`, `update_column(s)`, `update_all` or `state =` from other code) → call the method that owns the change. A change that has a method of its own, or side effects, is made by calling that method: an AASM event for a state, the model's own method, or the service that owns the change, such as `Runners::Infrastructure::Store::Environments` for a runner environment's hold and state.
  - **No `update_all` or `update_column(s)` on such columns without a strong reason.** They skip callbacks and validations. A strong reason is, for example, a bulk write that cannot be done row by row. When there is one, the owner offers the write as its own method, a comment there says why, and that method does explicitly what the skipped callbacks would have done (signals, broadcasts, counters). A handful of rows, or one query saved, is not a reason: load the records and call the method on each.
  - **A move the state machine lacks is added to the state machine.** A `state` value is never written past it because no event offers that move.
  - **Ordinary edits stay plain.** An attribute with no owner method and no side effects, such as a name saved from a form, is still written with `update!`.
  - **Examples:**
    - Freeing a machine. `Runners::ContactLoss` and `Runners::Revocation` did `update_all(current_session_id: nil)`, while `Runners::Machines.release!` saves the row. `update_all` runs no callback, so each of them sent the relay's signal by hand. A session has at most one machine row (`current_session_id` has a unique index), so there was nothing to save by skipping the callbacks. #270 replaces both with one `Runners::Machines` method that saves the row.
    - Done: `AdmittedPhaseActivity#finalize_session` wrote `TerminalSession#state` with `update!`, using moves the state machine does not offer (`finished → failed`, `running → finished`). #273 added those moves to the state machine as events (`finish_without_request`, `fail_after_finish`), and `AdmittedPhaseActivity` now calls `Sessions::Lifecycle.finalize`, which fires the event for the move. #283 made `no_direct_assignment` raise on a direct write, and moved the effects of a move (waking the run, the relay's `session_ended`) into `Sessions::Lifecycle.transition!`.
  - **Review:** code review flags a new violation as `[Must]`.
- **Never** put production identifiers in the repository (documents, code comments, commit messages, PR descriptions): record ids (credentials, sessions, users, runs, board comments), token digests or their prefixes, production sizes or hostnames → describe the event in general terms: "a held Builder ID login was refused; a retry minutes later worked". The repository is public.
- Existing code that breaks these rules is not a precedent: new code doesn't copy it
