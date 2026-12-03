# Trackers chosen per session

**Built 2026-12-02 (#968).** Implemented (task #296), from the design of round 2. Builds on [session-integrations.md](./session-integrations.md) (#295, implemented
in #298) and [task-tracker-integrations.md](./task-tracker-integrations.md). It is implemented as **one task**; §8 gives the order.

**Departures in the build (#296):**

- The data migration (§7.2) also gives the trackers to a workflow that has `inherit_all_project_resources`: such a workflow
  is served every tool of its project, the `tracker_*` tools among them, so it uses trackers today without a tool link.
- A step session whose step has moved on to the session that restored it (a suspended one) is matched to its step run
  through `metadata.step_run_id` by the migration, so it gets its workflow's set.
- Every picker (the builder, the Triggers page and the new-session form) gets its trackers from one resource,
  `TrackerPickerResource` (extended with `externalProject`, `primary`, `access`, `hostsRepository`, `mentionsRecognized`).
- The context builder is `ContextBuilders::AvailableTrackers`: a `ContextBuilders::Trackers` class would shadow the
  `::Trackers` namespace inside `ContextBuilders`.
- `TenantScope.owned` has a `ProjectTracker` rule (the tenant validator of `TerminalSession#trackers` needs one).
- Project move changes nothing: a tracker moves with its project, and links to a tracker the move detaches stay inert.

## 1. Why

#295 gave a session an explicit *integration set*. Trackers were left out on purpose. Today:

- A tracker is a `ProjectTracker` row: one external project (a Jira project, a Linear team, a GitHub Project, …) mapped
  into one Aixle project, with a `handle`, an `access` (`read_write` / `read_only`), a `status` and at most one `primary`
  per project.
- Every `tracker_*` tool resolves its target through `Trackers::TargetResolver`, which reads **every attached tracker of
  the project**. `tracker_list` lists them all.
- So any session that has the tracker tools (attached by #290) can read and write any tracker of the project, whatever
  its workflow was meant for.

Wanted (the task): (1) the trackers a session may use are set explicitly on a workflow, a step, an interactive or API
session and wherever else a session starts, as #295 does for integrations; (2) `tracker_*` and `tracker_list` work only
with that set; (3) a run started by a tracker event keeps its tracker; (4) existing workflows keep the trackers they use.

## 2. How trackers reach a session today

| Part | Today | Where |
|---|---|---|
| Entitlement | none: the project's `attached` trackers (not `detached`) | `Trackers::TargetResolver#trackers`, `InternalTools::TrackerList` |
| Tool served | the tool is attached (#290) **and** `connected?("tracker")` | `Tools::Context#connected_providers`, `Tool.active_integration_providers` add `Trackers::CAPABILITY` when the project has a usable tracker |
| Target choice | `tracker` handle (or numeric id) → the run's pinned tracker → the tracker an issue reference belongs to → the project's primary → the only usable tracker → error listing the handles | `TargetResolver#resolve!` |
| Read-only | `ProjectTracker#access`; `writable_tracker!` raises `read_only`, naming the primary as a hint | `InternalTools::Concerns::TrackerContext` |
| Run affinity | `shared_context["tracker"]` (`project_tracker_id`, `handle`, `issue`, …) is written by `Trackers::TriggerSupport.run_context` from the event | `TargetResolver#pinned!`, `ContextBuilders::TrackerContext` |
| Repository hosts as trackers | GitHub, GitLab and Azure Boards are trackers through their own `ProjectTracker` rows (`Trackers::PROVIDERS`); a repository of the same host is a separate entitlement | `Repository#integration`, `session_repositories` |

Every `tracker_*` tool goes through `resolve_tracker!` / `writable_tracker!` (the only `ProjectTracker` readers under
`app/services/internal_tools/` are `TrackerContext` and `TrackerList`), so there is one choke point to change.

**A defect found on the way.** `SessionConfigResolver#origin_integration_ids` reads `shared_context["tracker"]["id"]`, but
`TriggerSupport.run_context` writes `project_tracker_id`; `"id"` is never set, so the tracker's integration is not added to
the set today and no test covers it. §4.3 removes that code, so the mismatch does not carry over.

## 3. Approach

**The entitlement is a set of `ProjectTracker` ids on the session**, next to the integration set, resolved once when the
session is built and stored on it. The `tracker_*` tools and the gate read `session.trackers`, never the project's trackers.

A *tracker set* is:

1. the trackers attached explicitly (workflow base list, step list, interactive or API session), plus
2. the *origin* tracker of the run: the `ProjectTracker` named by `shared_context["tracker"]["project_tracker_id"]`.

A tool called with a handle outside the set is refused as "not attached to this session", the way `resolve_repository!` is.

### 3.1 Why `ProjectTracker`, not `Integration`

An integration is a connection, and one connection serves many trackers (a Jira site, many Jira projects; an Azure DevOps
connection, many Azure projects). The agent addresses a tracker by handle, and `access` and `primary` are properties of the
`ProjectTracker`. Attaching connections would let a workflow reach every external project on the connection, and could not
express "Jira project A but not B". So `ATTACHABLE_PROVIDERS` and `session_integrations` are **not** extended.

**Alternatives considered**

- *Extend `Integration::ATTACHABLE_PROVIDERS` with the tracker providers.* Entitlement would be per connection, not per
  tracker, and a GitHub or Azure connection attached for a tracker would join the integration set and widen
  `connected_providers` (pull-request and Azure build capabilities). Rejected.
- *Attach by provider ("this workflow uses Jira").* Brings back the arbitrary pick. Rejected.
- *Store the set in `session_config` jsonb.* Loses the FK cascade and tenant validation; the repo uses join tables. Rejected.
- *New `workflow_trackers` / `step_trackers` tables.* `workflow_resource_links` / `step_resource_links` already hold ordered,
  per-owner, cascading lists and #295 added a column the same way. Chosen: a column.

## 4. Data model

### 4.1 Storage (follows `db/migrate/20261127133317_add_session_integrations.rb`)

One migration:

- `workflow_resource_links` and `step_resource_links` gain `project_tracker_id` (nullable bigint, FK to `project_trackers`
  `on_delete: :cascade`, partial index `WHERE project_tracker_id IS NOT NULL`, partial unique `(workflow_id, project_tracker_id)` /
  `(step_id, project_tracker_id)`). The `*_one_resource` check is rebuilt with `project_tracker_id` added to
  `num_nonnulls(...)` (`LINK_KINDS` of that migration plus `integration_id` plus the new column).
- New table `session_trackers (terminal_session_id, project_tracker_id)`, both FKs cascading, unique pair index, `id: false`.

In code: `ResourceLink::COLUMNS` gains `tracker_ids: :project_tracker_id` and `belongs_to :project_tracker, optional: true`;
`Workflow` gets `base_tracker_ids`, `Step` gets `tracker_ids`, both via `resource_lists`; `TerminalSession` gets
`has_and_belongs_to_many :trackers, class_name: "ProjectTracker", join_table: :session_trackers, association_foreign_key: :project_tracker_id`.

### 4.2 Validation

- `ProjectOwnedReferences::OWNERS` gains `trackers: ->(project) { ProjectTracker.for_project(project).attached }`. `Workflow`,
  `Step` and `TerminalSession` validate their lists with it, like `base_aws_oidc_role_ids`, using `validate_owned_ids` and
  `TenantIdsValidator`. `lenient: false`: an unknown or foreign id is a 422, never dropped, because the list is access.
- A `System` workflow cannot hold trackers (no project): validate absence, as for integrations.
- A `detached` tracker is refused on a new attachment (`attached` scope). A link made earlier stays when the tracker is detached
  (§7.3). The `validate_owned_ids` "added ids only" rule already leaves an existing stale id editable.
- `TenantScope.owned` has no `ProjectTracker` rule and needs none: a tracker belongs to exactly one project, so the scope is `for_project`.

### 4.3 Resolution

`SessionConfigResolver` gains `tracker_ids` in `resolve` and `trackers` in `resolve_with_breakdown`, next to `integration_ids`:

- **Workflow step:** `workflow.base_tracker_ids + step.tracker_ids`, additive, **not** widened by
  `inherit_all_project_resources` (same rule as AWS roles and integrations: access to an external account is never implied).
- **Standalone session:** `session.tracker_ids`.
- **Origin:** `resolve_origin_tracker_ids` reads `shared_context["tracker"]["project_tracker_id"]` (the key `run_context` writes)
  and keeps it if the tracker belongs to the project. Origin applies to workflow sessions only, as the run exists only there.
- **`origin_integration_ids` stops adding the tracker's integration.** Tracker access is now its own set; putting the tracker's
  connection into the integration set would add `github` / `azure_devops` providers to `connected_providers` (pull-request and
  Azure build capabilities) for a run that attached neither. The Slack/Teams part stays.

`SessionService#attach_resolved_resources` sets `session.trackers = scoped_trackers(config[:tracker_ids], session)`, resolving
through `ProjectTracker.for_project(project).attached` (see `scoped_integrations`).
A session without a project has no trackers.

## 5. Interface changes

### 5.1 Setting the set

Same places and same shape as §5.1 of #295:

- **Workflow builder:** a "Trackers" list on the workflow base resources (`BaseResourcesTab.tsx`) and on the step editor
  (`SessionEditorPanel.tsx`), next to Integrations; `builderDraft.ts`; `WorkflowResource` / `StepResource` expose
  `baseTrackerIds` / `trackerIds`; `Api::V1::Projects::Workflows::AggregatesController` and `StepsController` permit them.
  Choices are the project's attached trackers, each shown by name, handle, provider and its Read-only / Primary badges.
- **Personal MCP (Aixle Builder):** `create_workflow`, `update_workflow`, `create_workflow_step`, `update_workflow_step`,
  `get_workflow`, `validate_workflow` take and return `tracker_ids`; a new `list_trackers` personal tool (sibling of
  `list_integrations`) returns id, handle, name, provider, external project, primary, access, status.
  `validate_workflow` warns when a step has `tracker_*` tools but the workflow has no tracker in its set.
- **Interactive and API sessions:** `SessionService.create_and_start` and `Api::V1::TerminalSessionsController` accept
  `tracker_ids`. **Omitted means none**, as for integrations. `NewPage.tsx`, `NewSessionDrawer.tsx` get the picker, which
  preselects the project's **primary** tracker only (see §9, decision 6). `RunWorkflowDrawer.tsx` shows the workflow's set read-only.
- **Restoring a suspended session:** `Sessions::Restore::RESOURCES` gains `tracker_ids: :trackers`. A tracker detached
  since is listed in the restore notice, not dropped silently (`available?`).
- **Other code that copies a session's resources** (found on `develop` for #295): `Checkpoint`, `Suspension`, `Lifecycle` need
  nothing. If the implementation finds a path that copies `integration_ids`, it copies `tracker_ids` too.
- **Other session starts** all end in a workflow or the form above: Slack and Teams runs, pull-request, webhook, email and
  board-column triggers, schedules and meta-workflow sessions use the workflow's set. **Tracker-triggered runs** add the origin
  tracker (§4.3). The Aixle Builder session gets no trackers.
- **Versions, templates, copies:** `Versions::Snapshots::Workflow`, `versionSchemas.ts`, `versionHistory.ts`, `WorkflowDuplicator`
  (+ `DependencyCopier`), `Templates::Exporter` / `Installer` / `SetupChecklist` and `ProjectMove::Preflight` carry the list as
  they carry `integration_ids`. Trackers are not exported by value: the exported template says "needs a tracker" in the setup
  checklist and the installer leaves the list empty. Duplicating inside a project keeps the ids; moving a workflow to another project
  drops them and lists them in the preflight (`ProjectMove::Mover` already detaches trackers).

### 5.2 What the agent is told

A new `ContextBuilders::Trackers`, applicable when `session.trackers` is present, renders in `<available-resources>`:

```
## Available Trackers
| Handle | Provider | Project | Access | Default |
Pass the **handle** as `tracker` to the tracker_* tools.
```

It shows no credentials or URLs. `Default` marks the tracker used when no `tracker` is passed (§6.2): the primary if it is in the set and usable, else the only usable tracker of the set. The existing
`ContextBuilders::TrackerContext` ("Triggering issue") is unchanged.

## 6. Tools and gates

### 6.1 The gate

`Tools::Context#connected_providers`, with a session, adds `Trackers::CAPABILITY` only when `session.trackers` holds a
usable tracker (`status` active and `integration.active?`, the `ProjectTracker.usable` scope). Without a session
(pickers, `Tool.active_integration_providers`, project pages) it stays project-wide, so tracker tools can still be attached.
`Tools::Context#attach_message("tracker")` says "No tracker is attached to this session. Attach one to the workflow, the step
or the session." when the project has a usable tracker that is not in the set (`project_connected?` gets the same check).
A session whose set is empty is not served the tracker tools at all; the tools are also refused if called, as defence in depth.

### 6.2 `Trackers::TargetResolver`

It takes `session:` (the set) instead of reading the project's trackers: `TargetResolver.new(project:, workflow_run:, trackers:)`,
where `TrackerContext#resolve_tracker!` passes `session.trackers`. Order is unchanged, restricted to the set:

1. `tracker` argument (handle or id). In the set: used (and must be usable). Not in the set: error `tracker_not_attached`,
   "Tracker 'x' is not attached to this session", with `details: { trackers: [handles of the set] }`. The error does not say whether
   another project tracker with that handle exists.
2. the run's pinned tracker (`project_tracker_id`). It is always in the set (§4.3). Not usable now: `tracker_unavailable`, as today.
3. the tracker an issue reference belongs to (`owns_reference?`), among the set's usable trackers.
4. **the primary:** the project's primary tracker **if it is in the set and usable**. An unusable primary is skipped, as
   `usable.find(&:primary?)` does today; the resolver then continues with step 5.
5. the only usable tracker of the set.
6. otherwise `tracker_required` listing the set's handles. An empty set gives `no_tracker`
   ("No tracker is attached to this session"). The project's primary is never used when it is not in the set, and
   row order never decides.

So "primary" keeps one meaning: a property of the project, honoured when the session may use it and it is usable. `Default` in §5.2 and in
`tracker_list` is the result of steps 2, 4, 5 without an issue reference.

### 6.3 `tracker_list` and read-only

- `tracker_list` returns only the set. Fields stay: handle, provider, name, external_project, primary, access, usable,
  started_this_run; plus `default` (boolean, §6.2: true for the tracker that steps 2, 4, 5 pick; a primary that is not usable is not the default). Its description changes from "the trackers connected to this project" to
  "attached to this session".
- **Read-only stays a property of the tracker, not of the attachment.** `ProjectTracker#access` is checked by `writable_tracker!`
  as today. Attaching a read-only tracker gives read tools only, and a session cannot gain write access by attaching it.
  The `read_only` hint that names the primary names it only if it is in the set (otherwise the hint names the set's writable
  trackers, or nothing). A per-attachment read-only flag is deferred (§10).
- A read-only tracker can be the only tracker of a set; the write tools then fail with `read_only`, which is the right answer.

### 6.4 Repository hosts used as trackers

GitHub, GitLab and Azure Boards trackers are separate from the repositories of the same host:

- Attaching a repository gives the `pull_request_*`, `git` and `gh` access of that repository. It does **not** put any tracker
  of the same connection into the tracker set. A GitHub issue is reachable through `tracker_*` only if the matching
  `ProjectTracker` is in the set.
- Attaching a tracker does **not** attach a repository or the connection's integration.
- The two attachments are independent in both directions, because they grant different things (code and CI on a repository,
  issues in a board). The builder shows a hint in the Trackers list when the tracker's connection also hosts an attached
  repository, so the choice is visible; there is no coupling in code.
- `PullRequestContext` (`app/services/internal_tools/concerns/pull_request_context.rb`) reads the run's tracker issue from
  `shared_context`; that is not a tracker tool and is unchanged.

### 6.5 Code that is not a session tool

Unchanged, because it acts for the platform and not for an agent: `Trackers::EventPipeline`, `RunStatusReporter`,
`CopyAttachmentsJob`, `EnsureEventDeliveryJob`, trigger bindings (`project_tracker_id`), the Trackers page and `Trackers::Provisioning`.
A trigger binding for tracker X on workflow W does not need X in W's list: the run adds X as the origin tracker.

## 7. Existing workflows and sessions

Same shape as §7 of #295: no fallback in the gates and a data migration with its own SQL, run once at the deploy.

### 7.1 What "the trackers they use today" means

Today a session reaches every non-detached tracker of its project, provided it has tracker tools. So a workflow that
uses trackers keeps **every attached tracker of its project**. A workflow *uses* trackers when a `tracker_*` tool is attached
to its base list or to any of its steps (the state #290's migration left for every workflow that had tracker tools).

A trigger binding does not count. A workflow without tracker tools cannot use a tracker, and a run started by a tracker event
gets its origin tracker anyway (§6.5). A person narrows a workflow afterwards. A workflow with no tracker tool gets nothing.

### 7.2 Data migration

One **data migration** that carries its own SQL and loads no app class (like `BackfillSessionIntegrations`). It runs once, at the
deploy. There is no `Trackers::Backfill` service, no `trackers:*` rake task and no second run after the rollout: the integrations
equivalents are being removed as dead code in #317. The migration has no automated test and is checked by hand (§11).

- **Workflows:** for every project workflow that uses trackers (§7.1), add a `workflow_resource_links` row for every
  `project_trackers` row of its project with `status <> 'detached'` (active and error), not already linked. Steps are not touched.
- **Sessions in scope:** `TerminalSession.not_ended` plus `suspended` (the states `not_started`, `queued`, `running`, `ready`,
  `finishing`, `suspended`), as for integrations. Others get nothing.
  - workflow sessions: the workflow's set (as migrated) plus the step's, plus the origin tracker of the run;
  - standalone sessions that have a `tracker_*` tool attached (`session_tools`): every non-detached tracker of the project;
  - a session with no tracker tool gets nothing.
- **Sessions that old code starts during the rollout** get no trackers. Accepted: the window is minutes.
- Idempotent: an existing link or row is not added again.

### 7.3 Lifecycle after the cut

- **New tracker connected or provisioned after the deploy** (`Trackers::Provisioning`, the Trackers page): not in any existing
  workflow's list until a person attaches it. It is the main behaviour change; the CHANGELOG says so, and the Trackers page tells
  the person that workflows must attach it.
- **Omitted `tracker_ids` for API clients and saved integrations:** per decision 6, a standalone session created without `tracker_ids`
  has no trackers, even if it has `tracker_*` tools. Existing API clients and saved integrations that omit the field lose tracker
  access for new sessions after the deploy. The API docs and the CHANGELOG announce it (§8 step 7). The API response adds no warning.
- **Detach:** `ProjectTracker#detach!` keeps links and `session_trackers` rows; the tracker is not `usable?`, so tools refuse it
  ("not usable right now"), and the gate ignores it. `reattach!` makes it usable again for the workflows that still link it.
  A hard delete cascades the links.
- **Making a tracker primary, or changing `access`:** takes effect on the next call, as today; nothing is copied to the session.
- **Running sessions** keep the set they were built with. Removing a tracker from a workflow does not change a running
  session; the tracker's `usable?` state and `access` are read live on every call.
- **Suspended sessions** are restored through `Sessions::Restore` (§5.1), so they keep their set.
- **Handle rename:** links are by id, so attachments survive; prompts that name the old handle fail with `tracker_not_attached`
  / `not_found`, as they do today.

### 7.4 Rollback

The data from the migration is inert until the gate changes. Reverting the gate and resolver step (§8, step 5)
restores the project-wide behaviour.

## 8. Order inside the task

1. **Model and storage:** migration, `ResourceLink`, `Workflow` / `Step` lists, `OWNERS`, validation, `TerminalSession#trackers`.
2. **Resolver and session build:** `resolve_tracker_ids` (+ breakdown), origin tracker, removal of the tracker part of
   `origin_integration_ids`, `SessionService` attach, params for standalone and API sessions (omitted = none).
3. **Attaching end to end:** builder UI, personal MCP, new-session form, `Sessions::Restore`, versions, templates, duplicator, project move.
4. **Data migration:** the one migration of §7.2, release checklist. Nothing reads the set yet.
5. **Gates and tools (the switch):** session-aware `connected_providers` / `attach_message`, `TargetResolver` over the set,
   `tracker_list`, `writable_tracker!` hint. After 3 and 4.
6. **Agent context:** `ContextBuilders::Trackers`.
7. **Docs:** `docs/user-guide/trackers.md` and its portal mirror (primary, handle, read-only, attach per workflow), the
   `workflows` guide, API docs (state that omitted `tracker_ids` means no trackers, so API clients and saved integrations must send it), `task-tracker-integrations.md` §7.2 note, `session-integrations.md` §5.3 and §11 (trackers moved here), CHANGELOG.

## 9. Decisions and assumptions

1. **Set of `ProjectTracker` ids, not integrations.** Source: §3.1; the `tracker` argument is a handle of a `ProjectTracker`.
2. **Storage in `workflow_resource_links` / `step_resource_links` plus `session_trackers`.** Source: #295 §3, §4; implementation-patterns (Tenant References).
3. **Not widened by `inherit_all_project_resources`.** Source: #295 decision 3.
4. **Origin tracker is in the set**; tracker-started runs keep their tracker (task point 3). Source: `TargetResolver#pinned!`, task.
5. **The tracker's integration no longer joins the integration set as origin.** Source: §4.3; it never worked (`"id"` vs
   `project_tracker_id`), and it would widen provider capabilities.
6. **Omitted `tracker_ids` means none** for API and interactive sessions, as #295 decision 6. The form preselects the primary
   tracker only (assumption: least privilege; #295 preselected every default because chat and Coder had no per-tracker choice).
   A person who wants more picks them.
7. **Primary is honoured only inside the set;** no fallback to the project primary. Source: task, "tools work only with the trackers of the set".
8. **Read-only is a property of the tracker, not of the attachment.** Source: `ProjectTracker#access`; a flag per attachment is not asked for.
9. **Repositories and trackers are separate attachments** in both directions (§6.4). Source: #295 decision 1 (repositories
   already entitle their host's integration; trackers did not go through them) and the task's wording.
10. **Existing workflows keep every attached tracker of the project if a `tracker_*` tool is attached to them** (§7.1); trigger bindings do not count. Source: task point 4, #295 §7, Alex's decision on round 2.
11. **The migration runs once; no service, no rake tasks, no second run.** Source: Alex's decision on round 2; #317.
12. **One implementation task.** Source: the change is the same shape as #298 and §8 orders the risk.

## 10. Deferred

- A per-attachment read-only flag, and a per-run override of the set (as #295).
- Narrowing existing workflows to the tracker of their binding (a person does it).
- A second backfill run for sessions started by old code during the rollout.
- Attaching a tracker automatically when a trigger binding is created for it (the origin rule already covers the run).
- Naming the tracker set in triggers (a binding already names one tracker).

## 11. Testing

Conventions: `test/models`, `test/services`, `test/integration`, factories `:project_tracker`, `:integration`, frontend under `app/frontend` tests.

- **Models:** `ResourceLink` with trackers; `Workflow` / `Step` / `TerminalSession` list validation (foreign project, other company,
  detached, unknown id → rejected; system workflow rejected; stale existing id stays editable).
- **`SessionConfigResolver`:** workflow + step additive, not inherited, standalone, origin tracker from `shared_context`
  built by `Trackers::TriggerSupport.run_context` (not a hand-made hash, to catch the key mismatch), origin tracker of another
  project ignored, `origin_integration_ids` no longer holds the tracker's integration, breakdown.
- **`TargetResolver` and tools** (`test/services/internal_tools/tracker_tools_test.rb`): handle outside the set is refused with
  `tracker_not_attached` and lists only the set; primary in the set, primary in the set but not usable with another usable tracker in the set (resolves to that one, and `default` marks it),
  primary out of the set with two trackers (`tracker_required`),
  one tracker, empty set (`no_tracker`); pinned tracker; issue-URL owner restricted to the set; a read-only tracker in the set
  (read works, write is `read_only`, hint omits a primary outside the set); detached tracker in the set is unusable;
  `tracker_list` returns only the set with `default`.
- **Gate:** `Tools::Context` with a session: tracker capability only with a usable tracker in the set; project-wide without a session;
  `attach_message`. Update `terminal_session_available_tools_test.rb`: a tracker-triggered run is served the tracker tools only if attached,
  and the origin tracker is in `session.trackers`.
- **Session build and restore:** `SessionService` attach; `Sessions::Restore` keeps the set and lists a detached tracker in the notice.
- **Data migration:** no automated test. Checked by hand on staging and locally: set up a workflow with a tracker tool and two
  trackers (one detached), a workflow with a tracker trigger only (gets nothing, still runs on its origin tracker), a workflow with neither, a standalone session with and without a tracker tool, a finished session (gets nothing), a rerun of the migration (no duplicates), a running and a suspended session; after it, each
  has the expected set, a run of the first still calls `tracker_get_issue` on either tracker, and the suspended one restored keeps its set.
- **Requests (`test/integration`):** workflow aggregates, steps and terminal sessions API accept and return `tracker_ids`; a foreign
  or detached tracker is a 422; omitted `tracker_ids` gives no trackers.
- **Contexts:** `ContextBuilders::Trackers` rendering and no secrets. **Frontend:** `builderDraft`, `NewSessionDrawer` picker,
  `versionSchemas` (follow the integration tests).

## 12. Edge cases and risks

- **Prompts and skills that call `tracker_*` in a workflow with no tracker attached** fail after the switch. The migration covers
  every existing workflow that has the tools; `validate_workflow` warns for new ones.
- **A tracker added after the deploy is invisible to existing workflows** (§7.3). Mitigated by the notice on the Trackers page and the CHANGELOG.
- **API clients and saved integrations that omit `tracker_ids`** start standalone sessions with no trackers after the deploy (§7.3). Mitigated by the API docs and the CHANGELOG, which say so; there is no response warning.
- **Empty set with tools attached:** the tools are not served and, if called, return `no_tracker`. The agent context says so in the "Available Trackers" section.
- **Same handle in two projects:** handles are unique per project; the set is per session, so no clash.
- **Origin tracker later detached:** the run fails its tracker calls with `tracker_unavailable`, as today.
- **Provisioning creates several trackers for one Azure connection:** each is attached or not on its own; attaching one of them
  gives no access to its siblings.
- **Gate cost:** `session.trackers` is one query memoised on `Tools::Context` with the provider set, as in #295.
- **Migration size:** the migration inserts one row per (workflow using trackers × tracker); both numbers are small per project.
- **Two code paths for the set:** `Workflow#base_tracker_ids` and the origin are merged only in the resolver; nothing else
  may compute the set.
