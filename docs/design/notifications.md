# In-app notifications: an Inbox for what needs you and what happened to your work

**Status:** Built 2026-12-06 (#1016). Where the build departs from this proposal: §13.
**Date:** 2026-12-06
**Baseline:** `develop` @ `bb1eba22b`
**Related:** [project-teams.md](./project-teams.md) (run hand-off between team members),
[session-suspend-restore.md](./session-suspend-restore.md) (session emails),
[email-triggers.md](./email-triggers.md) (`status_reporting` back to the origin)

---

## 1. Problem

Flow tells people almost nothing inside the app.

- **A step waits for a decision nobody hears about.** A run started from the web or MCP is
  `interactive` by default (`WorkflowRun#mode`). Each interactive step waits up to 23 hours
  (`WorkflowExecutionWorkflow::INTERACTIVE_TIMEOUT`) for a person to finish its session, skip it or retry it, then fails.
  The run's owner is not told.
- **Runs end silently.** A run started from the web or MCP that fails, finishes or is cancelled
  reports nowhere. `WorkflowRun#announce_transition` reaches only runs with a `TriggerDispatch`,
  and only their origin: a Slack or Teams thread, a tracker issue, an email thread.
- **Run trouble is invisible.** A run paused on a refused agent login (`Sessions::AuthPause`, up to
  12 hours), a step stopped by a provider quota, or a run handed to another team member
  (`ProjectTeams::Handoff`) leaves no message for anyone.
- **Tasks have no signal.** Assigning a task, or commenting on it, tells nobody. Bulk assignment
  and assignment by an agent (`InternalTools::BoardUpdateTask`) are not even in the task's activity.
- **Admins miss join requests.** Someone who signs in with a verified company domain while
  `auto_accept_users` is off gets an `invited` membership with no inviter (`Auth::DomainAutoJoin`).
  They see "awaiting approval"; no admin is told.

What exists: about ten mailers sent straight from callbacks and services, none of them optional,
and `BoardActivity`, a per-board feed with no recipient and no read state.

## 2. Decisions

| # | Decision |
|---|---|
| D1 | **In-app only.** Each kind is either shown in the Inbox or not sent. No email channel in this design. The existing emails keep going as they do today. |
| D2 | **Personal and project notifications only.** Nothing is addressed to a whole company. An event only admins can act on goes to each admin as their own notification (join requests, §3). Release announcements, added later, are the exception: they go to every person and belong to no company (§14). |
| D3 | **One Inbox per person** at `/notifications`, outside `/company/<slug>/`, like `/profile`. It holds every workspace's notifications. The workspace name shows only to people with more than one active membership. |
| D4 | **Entry point:** an "Inbox" item at the top of the sidebar with the unread count, in both sidebar contexts. The same count prefixes the browser tab title: `(6) Aixle Flow`. No bell, no popover. |
| D5 | **Recipients come from a relation:** my run, my task, my credential, my team. Access to a project is never enough to receive its notifications. Access is a filter, applied at fan-out and again when the Inbox is read. |
| D6 | **Settings:** one switch per kind, for all projects, in Profile → Notifications, plus a list of muted projects. A muted project sends nothing except kinds that wait for your decision (`passes_mute`). |
| D7 | **Runs by source.** "A run failed" and "A run finished" each split into runs I started and runs a trigger started as me. Defaults: failed on for both, finished on for mine and off for trigger runs. |
| D8 | **Repeats collapse.** Notifications with the same group key fold into one unread item with a count ("Nightly triage failed 12 times"). |
| D9 | **Notifications that need an action resolve themselves.** When anyone handles the thing, the item shows Done and who did it. It leaves "Needs action" but stays in "All". |

## 3. Kinds

A kind is a code-first entry (§5.1). "Run owner" is `workflow_run.user`: whoever started the run,
or the trigger's run-as user or the team member it picked. "Mine" means `source` is `web`, `mcp`
or `retry`; "trigger" means `source: trigger`. The person who caused an event is never notified
of it.

### Needs your action

| Kind | Recipients | Default | Resolves when | Published from |
|---|---|---|---|---|
| `step.awaiting_decision` | run owner | on, passes mute | the step run leaves `running` (skipped, retried, completed by its session, failed, cancelled) | `LaunchStepSessionActivity`, when the step does not auto-advance (`interactive`, or `mixed` without `auto_run`) |
| `review.requested` (added with interactive pages, #1009) | the task's assignee or assigned team members, and the run owner | on, passes mute | the review closes (a member's verdict, or someone in the page's chat), naming who and the verdict | `Pages::Reviews.open!`, for a review an automatic step opens |
| `run.paused_on_login` | run owner | on | the run resumes or ends | `Sessions::AuthPause#pause!` |
| `agent_credential.needs_login` | credential owner | on | the credential works again | where `AgentCredentialMailer.refresh_failed` is sent today |
| `oauth_credential.needs_reconnect` | credential owner (user-owned credentials) | on | the credential is reconnected | where `OauthMailer.refresh_failed` is sent today |
| `membership.join_requested` | the company's admins (admin-only switch) | on | any admin accepts or removes the membership | `Auth::DomainAutoJoin`, the `invited` branch |
| `workers.held_up` | the company's admins and owners (admin-only switch), where we host | on | no session waits for the company's workers any more, or no interactive session holds one | `WorkerQueueNotice`, every minute ([worker-priorities.md](./worker-priorities.md) §8.1) |

### Runs

| Kind | Recipients | Default | Group key | Published from |
|---|---|---|---|---|
| `run.failed.mine` / `run.failed.trigger` | run owner | on / on | trigger: workflow + source | `WorkflowRunStateMachine` `fail` / `fail_before_start` |
| `run.finished.mine` / `run.finished.trigger` | run owner | on / off | trigger: workflow + source | `WorkflowRunStateMachine` `complete` |
| `run.cancelled` | run owner, when someone else cancelled | on | — | `WorkflowService.cancel` (needs the actor, §9) |
| `run.quota_exceeded` | run owner | on | run | `CompleteStepActivity`, the quota branch |
| `run.handed_off` | the previous and the new owner | on | — | `ProjectTeams::Handoff#reassign!` |
| `review.feedback` (#1009) | whoever opened the review (`requested_by`), when someone else submits, visitors included | on | review ("3 new reviews") | `Pages::Reviews.submit!` |

### Tasks

| Kind | Recipients | Default | Group key | Published from |
|---|---|---|---|---|
| `task.assigned` | the new assignee, or the members of the assigned team | on | — | `TaskService.update`, `TaskService.bulk_action` (set assignee), `InternalTools::BoardUpdateTask` |
| `task.commented` | assignee or assigned team members, and the task's creator, minus the author | on | task ("3 new comments") | `TaskService.add_comment`, `InternalTools::BoardAddComment` |

### Personal

| Kind | Recipients | Default | Published from |
|---|---|---|---|
| `team.membership_changed` (added, removed) | the member | on | `ProjectTeams::Management`, where `TeamMailer` is sent today |
| `session.suspended`, `session.restore_expiring` | the session's user | on | `Sessions::Lifecycle`, `Sessions::SuspensionExpiry` |
| `membership.role_changed` | the member | on | `CompanyMembership` callbacks |
| `membership.invitation_accepted` | the inviter | on | `CompanyMembership` callbacks |
| `app.signed_in` | the person, each time one of Aixle's own apps (Aixle Work, the CLI) is allowed to use their account; belongs to no company, and the client API cannot mark it read or archive it (docs/design/client-api.md) | on | `Notifications::AppSignIns`, from `Web::MCPAuthorizationsController#create` |
| `company_template.not_moved` | the workflow's publisher, or the company's owners and admins once the publisher has left | on | `Templates::MoveWorkflowCatalogJob` (docs/design/company-templates.md) |

`access_revoked` stays an email only: the person no longer sees that workspace's Inbox items.

## 4. Data model

```
notifications
  user_id        FK users,     on delete cascade
  company_id     FK companies, on delete cascade   -- tenant key, for read filtering
  project_id     FK projects,  null, cascade       -- null = personal
  kind           string, not null
  subject_type, subject_id                         -- WorkflowRun, StepRun, BoardTask, …; no FK
  actor_id       FK users, null, nullify           -- a person; agent or system goes in params
  params         jsonb, not null, default {}        -- snapshot: names and numbers only
  group_key      string, null
  count          integer, not null, default 1
  last_occurred_at, read_at, archived_at, resolved_at, timestamps

  index (user_id, last_occurred_at desc) where archived_at is null
  index (user_id) where read_at is null and archived_at is null            -- unread count
  unique (user_id, group_key) where read_at is null and archived_at is null
                                   and group_key is not null              -- collapse target
  index (subject_type, subject_id)                                        -- resolve

notification_preferences            -- overrides only; a missing row means the kind's default
  user_id FK cascade, kind string, enabled boolean
  unique (user_id, kind)

notification_project_mutes
  user_id FK cascade, project_id FK cascade, created_at
  unique (user_id, project_id)
```

`params` holds what the item needs once its subject is gone: workflow and step names, run and task
numbers, the actor's name, a comment's id. It never holds run output, logs or error text. Text that
can change or be deleted, such as a comment body, is read live from its record when the Inbox renders.

## 5. Delivery

### 5.1 Kinds in code

Each kind is a class under `Notifications::Kinds` registered in one `Notifications::Registry`,
in the same spirit as the `InternalTools` DSL. A kind declares:

- its category and settings label;
- its default, `passes_mute`, and whether only admins see its switch;
- `recipients(event)`, `group_key(event)` and `params(event)`;
- how it renders (title segments, meta line, link, action label).

The settings tab, the Alba resource and the preferences check all read the registry. A registry
test fails on a kind without a label or category.

### 5.2 Pipeline

```
domain seam (after commit)
  → Notifications.publish(kind, subject:, actor:, project:, event: {...})
  → Notifications::FanOutJob (Solid Queue)
      recipients from the kind
      − the actor
      − users without an active membership in the company
      − users without access to the project (Project#accessible_user_ids)
      − users who turned the kind off
      − users who muted the project, unless the kind passes mute
      → upsert per recipient: an open item with the same group key gets count + 1 and a new
        last_occurred_at; otherwise a new row
      → InertiaCable ping on each recipient's user stream: {type: "inbox_changed"}, no content

Notifications.resolve(kind, subject:, by:)  → resolved_at on open items, resolver's name into params
```

- `publish` never raises into its caller. It logs and reports to Sentry, as `announce_transition`
  does today.
- The job is enqueued after commit. Solid Queue lives in the same Postgres. A crash between the
  commit and the enqueue loses that one notification. That is accepted; there is no outbox.
- Temporal workflow code never publishes. Only activities do (`LaunchStepSessionActivity`,
  `CompleteStepActivity`), so workflow history and replay are unaffected.
- Some code changes state without the AASM callbacks: `update_column`, or an `update!` of `state`.
  Every seam in §3 gets a test that the kind is published when the transition happens through each
  path that reaches it.

## 6. Access

- **At fan-out:** the recipient must have an active membership in the company and, for a project
  notification, `Project#accessible_by?`.
- **At read:** the Inbox, the unread count and `mark all as read` only see items whose company the
  user is still an active member of, and whose project they can still access. When a membership is
  revoked or a collaborator removed, a job deletes that user's items for the company or project.
  The read filter is the guarantee; the deletion keeps the count query cheap.

## 7. UI

Mockups: inbox, settings, and the rejected bell variant, drawn on the design canvas for this
feature.

- **Sidebar.** An "Inbox" item above the navigation groups, with an orange count (`99+` cap). It
  shows as a dot in the collapsed sidebar.
- **Tab title.** `AuthLayout` prefixes `document.title` with the count.
- **Inbox page** (`/notifications`, `AuthLayout`):
  - tabs All / Unread / Needs action, and a project filter (a workspace filter for people in more
    than one);
  - items grouped by day: unread dot, kind icon, title, meta line (project, run or task, age), and
    one action where there is one (Open run, Review, Reconnect);
  - row actions: Mark as read, Archive, and a menu with "Mute project …", "Stop notifying me about
    …" (turns the kind off) and Notification settings;
  - Mark all as read; Load older (Pagy, `PaginationConcern`).
- **Settings.** A "Notifications" tab in `ProfileTabs`, at `/profile/notifications`:
  - sections Needs your action, Runs, Tasks, Personal, one switch per kind;
  - the two run sources as checkboxes under their switch;
  - admin-only rows marked "Admins only";
  - Muted projects with Unmute and a picker;
  - Reset to defaults;
  - changes save as you go.
- **Live updates.** The unread count is an `InertiaRails.always` shared prop (`inboxUnreadCount`),
  read through the partial index. The user stream already exists (`User` `broadcasts_to`). An
  `inbox_changed` ping reloads the count, and the Inbox list when it is open.

The Alba resource renders an item's title as segments (`[{text, strong}]`), its meta line, link and
action from the kind, so the frontend draws and never builds copy.

## 8. Decided in review

- Opening a run or task page marks its notifications read (a run's page also reads its steps'
  items).
- Retention: read or archived items are deleted after 90 days, unread ones after 180. A daily
  Temporal schedule does it.
- A group stays open while its item is unread. Reading it starts a new item at the next repeat.
- `task.commented` also reaches people who commented on the task before.
- A personal MCP tool, `list_my_notifications`, ships with the Inbox.

## 9. Changes outside the notifications code

- `WorkflowService.cancel`, `skip_step` and `retry_step` take `by:` (a user, or
  nil for the system), so `run.cancelled` can skip self-cancels and a resolved item can say who
  decided.
- `board_tasks.created_by_id` (new, nullable; old tasks have none), for `task.commented`.
- Bulk assignment and agent assignment go through one `TaskService` path, which records
  `BoardActivity` and publishes `task.assigned`.
- The run notifications hook into `WorkflowRunStateMachine` for every run, beside
  `announce_transition`, which stays trigger-only.

## 10. Later

- An email channel: a second switch per kind, List-Unsubscribe, and no email for an item already
  read in the app. The existing mailers then move under the preferences.
- Slack and Teams direct messages; browser push.
- An agent tool that asks a person a question (`human_help_requested` is declared in
  `BoardActivity` but nothing writes it). @mentions in task comments are built:
  [task-comment-mentions.md](./task-comment-mentions.md).
- Health notifications for admins: an integration disconnected, a runner unreachable, MCP tool drift,
  billing.
- Following a workflow or a project to get all of its runs.

## 11. Build order

1. Model, registry, fan-out, the Inbox page, the sidebar item, the tab title, the settings tab. Kinds:
   `step.awaiting_decision`, the four `run.failed` / `run.finished` kinds, `run.paused_on_login`,
   `run.cancelled`, `run.quota_exceeded`, `run.handed_off`.
2. `task.assigned`, `task.commented` (with `created_by_id` and the single assignment path), the
   Personal kinds, the two credential kinds and `membership.join_requested`.
3. Retention, and whichever §10 item comes first.

## 12. Risks

- **Noise from trigger runs.** A trigger that fails on every event would fill the Inbox without
  D8. Grouping ships with the first run kind.
- **Leaks through the snapshot.** `params` is the only copy that outlives its subject. Only names
  and numbers go in, and a test asserts the allowed keys per kind.
- **Cost of the shared prop.** The count runs on every Inertia request of a signed-in user. It
  reads one partial index with the company and project filter. Measure it before the sidebar item
  ships.
- **Missed seams.** A state change that skips the AASM callbacks skips the notification. §5.2's
  tests cover each path.

## 13. As built

Built in one PR with every kind in §3, retention and the MCP tool, so §11's order did not apply.
Where the build differs from the sections above:

- **Names.** The preferences service is `Notifications::Preferences`: a `Notifications::Settings`
  would shadow the global `Settings` config inside the namespace. The retention activity is
  `Activities::Inbox::PruneActivity` (`inbox_prune_activity`), because an `Activities::Notifications`
  would shadow `::Notifications` inside every activity. The schedule is
  `notification_prune_workflow`, daily at 04:25 UTC.
- **Live updates (§7).** The shared prop is `inbox: { unread_count, stream }`, sent with
  `InertiaRails.always`. The stream is a separate signed stream per user (`[user, :inbox]`), not the
  `User` model stream, and the ping is InertiaCable's `{type: "refresh"}`. `AuthLayout` subscribes
  once and reloads only `inbox`; the Inbox page subscribes for its own props. The count stops at 100
  (`limit(100).count`), which the `99+` cap needs.
- **Inbox page (§7).** The tab is labelled "Needs your action". The row menu also has Mark as
  unread. "Load older" raises the page's limit by 50 (up to 500) instead of using Pagy, so items
  read or archived in between never shift a page. The workspace name leads an item's meta line
  only for people with more than one workspace in the filter options.
- **Reading on open (§8).** Only a full visit to a run or task page reads its items. A partial
  reload, which every live update makes on a page left open, reads nothing, so a background tab
  does not read new comments nobody has seen (`Web::ApplicationController#read_notifications_about`).
- **Removed access (§6).** No job runs at the moment a membership is revoked or a collaborator
  removed. The read filter hides those items at once; the daily prune deletes the items of anyone
  no longer an active member of the item's company. Items from a project someone lost access to
  stay hidden until retention removes them.
- **Deleted tasks (§4).** `params` outlives a deleted subject, but a task's items only ever link to
  the task's page, which a deleted task no longer has. Deleting a task deletes its items
  (`Notifications.forget`, from `BoardTask` after destroy) and refreshes the open Inboxes; a
  migration deleted the items of tasks deleted before that. Run items need no such step: a run is
  deleted only with its project, and the project's items go with it.
- **Run kinds (§3, §9).** `run.failed.*` and `run.finished.*` are chosen by `WorkflowRun#source`:
  `trigger` publishes the `.trigger` kind, every other source the `.mine` kind. `run.cancelled` is
  published by `WorkflowService.cancel` only when it gets `by:` (the web, the personal MCP tools,
  a project move); cancellations by the system (session lifecycle, Temporal status updates) send
  nothing. `step.awaiting_decision` is published by `LaunchStepSessionActivity` only for a step
  that will wait: an `interactive` run, or a `mixed` run whose step does not auto-run.
- **Snapshot keys (§12).** There is no separate test of allowed `params` keys per kind: each kind's
  `params(event)` is the only writer and picks names and numbers. A comment's text is read from the
  comment when the Inbox renders.

## 14. What's new in a release

Added after the Inbox shipped: when the installation someone uses moves to a new release, they
get one item that lists what changed. The first kind that belongs to no company (D2); the
second is `app.signed_in` (§3, Personal).

- **When.** `release_announcement_workflow` runs every 10 minutes and calls
  `Notifications::Releases.announce!` with `Settings.app.version` (`APP_VERSION`). It announces a
  stable `X.Y.Z` newer than the newest row of `release_announcements`. A pre-release, a commit
  build (`develop`, staging) or a rollback announces nothing, and the unique `version` keeps it to
  one announcement however many workers run it. The deploy sends it, not the tag: people read
  about what they can already use.
- **What.** The sections of the image's own `CHANGELOG.md` after the last announced release, up to
  this one; the first announcement on an installation covers its current release alone. Only
  entries with a product area other than **Admin** are listed, each cut to its first sentence:
  entries without an area are for operators. A release with no such entry is recorded and tells
  nobody. `params` holds only the versions, and the list is read from the changelog when the Inbox
  renders.
- **Who.** One item per person with an active membership anywhere, not one per workspace, unless
  they turned off `release.published` ("What's new when Aixle Flow is updated", category
  **Product updates**). Rows are inserted in batches, not through `FanOut`.
- **No company.** `notifications.company_id` is null for these items. The Inbox shows them to
  their reader without a workspace name, a workspace's mute does not apply, and the prune removes
  them by age only.
- **Opening.** The item and its **Read the full changelog** link open `/changelog#vX.Y.Z`. An
  Inertia visit that follows a redirect drops the fragment, so `NotificationsController#show` sends
  a target with a fragment as a full page visit, and the page scrolls to that release and marks
  it. Each version heading on `/changelog` links to its own release.
