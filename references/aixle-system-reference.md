# Aixle Platform — System Reference

> The platform model for AI agents that configure Aixle: the Aixle Builder (inside
> a builder session) and callers of the personal MCP server. Tool names below are
> the personal-MCP / builder tool names. `test/references/aixle_system_reference_test.rb`
> checks this file against the code, so a renamed field or runtime fails CI here.

---

## 1. Overview

Aixle runs business processes as **workflows**: ordered **steps**, each executed
by an AI agent in its own container, launched by hand or by a **trigger** (a card
entering a board column, a Slack or Microsoft Teams message, an email, a schedule, a webhook, a custom event).

```
Company
└── Projects
    ├── Board ─ BoardColumns ─ BoardTasks (comments, attachments, gates)
    ├── Workflows ─ Steps ─ SubSteps
    │   ├── ColumnWorkflowBinding (column trigger) / TriggerBinding (other triggers)
    │   └── WorkflowRuns ─ StepRuns ─ TerminalSession (the container)
    ├── Agents, Tools, Skills, MCP servers, Repositories, Config items
    ├── Runners (the project's own)
    └── Assets
```

Runners also exist at company level and are shared by its projects; see §5.

**Scoping.** Workflows, agents, custom tools, skills, MCP servers, repositories
and config items all belong to exactly one **project**. Nothing is shared between
projects; to reuse a workflow elsewhere, `duplicate_workflow` copies it. The
exceptions: platform tools (code-defined, available to every project), internal
MCP servers, and **assets**, which can also be company-wide.

---

## 2. Board

A new project has no board. `setup_board` creates the first one, "Default" (key
`DEF`), from a preset — `simple_kanban` (3 columns), `dev_team` (7) or
`full_sdlc` (19). After that a project can have several boards.

**Board**: `name`, `key` (2–5 capital letters or digits, unique in the project,
`MAP` reserved; it addresses the board in URLs and tool calls), `version` (sent
back on `update_board`). A board is an ordered selection of the project's
columns: `list_boards`, `create_board`, `update_board`, `delete_board` (deletes
the grouping only; its columns and tasks stay). Tools that change one board's
layout (create and reorder columns) need `board` once the project has more than
one; every other tool works on the whole project.

**BoardColumn**: belongs to the project, and sits on any number of boards (its
tasks show on each) or on none. `name` (unique in the project, case and spaces
around it ignored), `purpose` (what the stage means — shown to agents). A column
runs at most one workflow, whichever board a card is moved on. A column with
tasks cannot be deleted.

**BoardTask**: belongs to the project and to one column; its `#N` number is
per project. `title`, `description` (markdown), `task_type` (epic, story, bug,
not_specified), `priority` (low, medium, high, critical), `tags`, `assignee_id`,
`parent_task_id` (one level: epic → story), `archived_at`. Tasks carry threaded
comments (with tags such as `tech_design`, `code_review`), file attachments, and
gates.

**Gate**: holds a task's column automatic trigger until something outside the run
decides. CI gates wait for a provider: types `github_checks_completed`,
`github_workflow_completed`, `gitlab_pipeline_completed`,
`azure_devops_build_completed`, `azure_devops_pr_policies_satisfied`,
`bitbucket_pr_statuses_completed`. Status: pending → resolved, or stale when the
provider never reported (stale stops blocking and counts as a failure). Step agents
open them with `board_create_gate`; CI webhooks and a reconciliation sweep resolve
them. A `review` gate is put on the task when an automatic step opens a page review
with `request_review`; a project member's verdict (approved passes, changes
requested fails) resolves it, and it has no TTL. Either kind may name `on_pass` and
`on_fail` columns of the task's project (exact names). When the task's last pending
gate ends, the gates that ended since the task last acted decide together: a
failure outweighs passes, the latest gate on the deciding side that names a column
moves the task there and that column's workflow starts; with no column named, or
the task's own, its column's workflow runs again. A person can remove a gate
(`delete_gate`).

---

## 3. Workflows

**Workflow**: `name` (unique in the project), `description`, `config`:

| `config` key | Meaning |
|---|---|
| `base_tool_ids` | tools every step gets |
| `base_skill_ids` | skills every step gets |
| `base_mcp_server_ids` | MCP servers every step gets |
| `base_mcp_tool_limits` | the only tools every step may call on a base MCP server, by server id: `{"7": ["search_issues"]}`. A server with no entry gets every tool. Only `http` servers take a limit |
| `base_asset_ids` | files every step gets |
| `base_repository_ids` | repositories every step gets |
| `base_config_item_ids` | secrets/variables every step may read |
| `base_aws_oidc_role_ids` | AWS roles every step may assume (the project's Cloud access integration) |
| `base_google_role_ids` | Google roles every step may get tokens for (the project's Cloud access integration) |
| `base_azure_role_ids` | Azure roles every step may get credentials for (the project's Cloud access integration) |
| `base_integration_ids` | Coder, Slack, Teams and Azure DevOps integrations every step may act through. Never inherited by `inherit_all_project_resources`; a session gets only the integrations attached to it, plus its repositories' and the one that started the run |
| `base_tracker_ids` | Trackers (`list_trackers`) the `tracker_*` tools of every step may work with. Never inherited by `inherit_all_project_resources`; a session gets only the trackers attached to it, plus the one that started the run |
| `base_page_ids` / `base_edit_page_ids` | Pages (`list_pages`) every step reads in `/workspace/pages/<id>/content/`, or may publish new versions of with `page_publish`. Pages the run or its task made are editable without being listed |
| `inherit_all_project_resources` | fall back to every project tool, skill, MCP server and repository |

Unknown config keys are rejected.

**Step** — one agent session, one container:

| Field | Meaning |
|---|---|
| `name`, `position` | |
| `instructions` | the task brief (markdown) — the most important field |
| `agent_id` | the persona that runs it (none: default persona) |
| `allow_non_interactive` | may run unattended; required for unattended triggers |
| `skip_policy` | `never`, `if_outputs_exist`, `manual` |
| `on_failure` | `retry`, `skip`, `fail` |
| `max_retries` | automatic retries |
| `depends_on_step_ids` | DAG: runs after these; independent steps run in parallel |
| `tool_ids`, `skill_ids`, `mcp_server_ids` | capabilities for this step |
| `mcp_tool_limits` | the only tools this step may call on its MCP servers, by server id, as in `base_mcp_tool_limits`. It narrows the workflow's limit: the step may call only a tool both allow. Saving `mcp_server_ids` keeps the limits of the servers that stay |
| `asset_ids` | files for this step |
| `repository_ids` | repositories cloned for this step |
| `runner_id` | the runner this step runs on (an id from `list_runners`, see §5); empty means the run's runner: the launch pick, else the workflow's, else hosted |
| `config_item_ids` | secrets/variables this step may read |
| `aws_oidc_role_ids` | AWS roles this step may assume (the project's Cloud access integration) |
| `google_role_ids` | Google roles this step may get tokens for (the project's Cloud access integration) |
| `azure_role_ids` | Azure roles this step may get credentials for (the project's Cloud access integration) |
| `integration_ids` | Coder, Slack, Teams and Azure DevOps integrations this step may act through, added to the workflow's `base_integration_ids` |
| `tracker_ids` | Trackers this step's `tracker_*` tools may work with, added to the workflow's `base_tracker_ids` |
| `page_ids` / `edit_page_ids` | Pages this step reads or may publish, added to the workflow's base lists |
| `preferred_model` | model id override |
| `reasoning_effort` | reasoning-effort level for the step's CLI (`low`, `medium`, `high`, …); unset is the CLI's default. Needs an explicit `required_agent_runtime` and `preferred_model` (a level without either is refused; clear it with them), and only a level that runtime takes for that model is accepted |
| `required_agent_runtime` | pin to one runtime (see §5) |
| `interface` | how the step's sessions run: `chat` (the CLI driven over its protocol) or `terminal` (the CLI's own screen); empty follows the profile of the person the run belongs to |
| `bmad_enabled` | install the BMAD Method in the step's container |
| `input_asset_specs`, `output_asset_specs` | `[{name, description}]` — what the step expects and produces |
| `origin_step_id` | on a draft's step only: the live step it was copied from (system-maintained) |

Every id on a step or a workflow's config must belong to the workflow's project
(platform tools, internal MCP servers and company assets excepted); the save is
rejected otherwise. On an update, an id list **replaces** the stored one.

**SubStep**: `name`, `instructions`, `position`, `required` — a checklist inside
one session, ticked off by the agent with `mark_sub_step`.

**Draft**: a hidden copy of a workflow, for changing one that is already in use.
`create_workflow_draft` opens it (one per workflow) and returns its id; it is edited
with the usual workflow, step and sub-step tools and test-run with `trigger_workflow`,
by that id, while triggers and board columns keep running the live workflow. A draft
takes no triggers, and a card its test run moves does not start the column's
workflow. `apply_workflow_draft` writes it onto the live workflow as one new version
(refused when the live workflow changed after the draft was made, unless
`overwrite`); `discard_workflow_draft` drops it; `get_workflow_draft_diff` shows the
difference.

**WorkflowRun** mode: `interactive`, `non_interactive`, `mixed`. Each step gets a
StepRun and a TerminalSession; files the step writes to `/workspace/outputs/`
become run assets.

---

## 4. Triggers

A workflow only starts when something launches it.

**Column trigger** (`ColumnWorkflowBinding`): a card entering the column starts
the workflow. One per column. `trigger_mode` `auto` (on entry) or `manual` (a
button); `cooldown_seconds` (default 5). An auto trigger waits while the task has
a pending gate or an active run.

**Other triggers** (`TriggerBinding`), created with `create_workflow_trigger`
`kind`:

| kind | fires on |
|---|---|
| `chat` | a message addressed to the bot in Slack or Microsoft Teams; `chat_provider` is `slack` or `teams` (needs that integration) |
| `schedule` | cron — `schedule_config: {cron, timezone, skip_while_running}` |
| `webhook` | an inbound HTTP call; the response carries the URL and a secret shown once |
| `event` | a custom platform event |
| `tracker` | a task tracker event: `tracker.issue.created`, `tracker.issue.status_changed`, `tracker.issue.assigned`, `tracker.comment.created`; `project_tracker_id` picks a tracker, none means any |
| `pull_request` | a review or comment on a pull request: `pull_request.review.submitted`, `pull_request.comment.created`; `repository_id` picks a repository, none means any repository of the project on GitHub, GitLab, Bitbucket or Azure DevOps |
| `email` | an email to the address the trigger gets on creation (16 random characters `@<inbound domain>`, or a chosen name and 10 random characters): `email.received`; needs inbound email set up on the deployment |

Fields: `name`, `event_type`, `filter_predicate` (JSON the event must contain;
supports `{"op", "value"}` operators and dot-paths), `subject_policy` (`none`,
`existing_task`, `create_task`, `find_or_create_task`) with `subject_column_id` and
`subject_title_template`, `trigger_mode`, `cooldown_seconds` (default 0),
`enabled`, `status_reporting` (`none`, `failures`, `lifecycle` — chat only: a status
card in the thread that follows the run; chat triggers default to it).
Chat triggers filter on `channel`,
`conversation.type` (`direct` for 1:1 chats) and `text` (the message without the
mention). Tracker triggers also take `aixle_changes`
(`ignore`, `other_workflows`, `always`): what a change Aixle itself made does.
Filter tracker events on `change.to.name` (the column), `change.to.category`,
`issue.type`, `issue.labels` (`includes`), `comment.mentions_me`, `text`.
Pull request triggers take `aixle_changes` too, and filter on `review.verdict`
(`approved`, `changes_requested`, `commented`), `comment.mentions_me`,
`comment.file`, `pull_request.target_branch`, `actor.name` and `text`. While one
of a trigger's runs for a pull request is still going, its further events for
that pull request start nothing.
Email triggers take an `email` object: `sender_policy` (`anyone`, the default;
`members`; `list`, with `allowed_senders` such as `alice@example.com` and
`@example.com`), `sender_name` for replies, and on
creation `address_name`, a readable start for the address (`deck-review-<10 random characters>@…`; without it
the address is all random).
A sender list or `members` lets in only senders that pass DMARC. Their
`subject_policy` is `find_or_create_task` (one card per email thread) or `none`;
the title template defaults to `{{email.subject}}`; `status_reporting` is
`failures` (a short failure email to the sender, the default) or `none`. Filter
on `email.subject`, `email.from.address`, `email.from.domain`, `email.tag` (the
`+tag` of the address), `email.is_reply`, `email.has_attachments`,
`email.authenticated`; the body is not filterable. The run gets
`/workspace/assets/email.json` (fields plus the full text) and the attachments
as input assets. One run per thread at a time, as for pull requests.

Rules enforced on save:
- Chat, schedule, webhook, event, tracker, pull request and email triggers, and column
  triggers in `auto` mode, need `allow_non_interactive` on every step.
- `schedule` needs a cron expression; give a timezone too, or it runs in UTC and
  drifts an hour across daylight saving. `skip_while_running: true` skips a tick
  while a run the trigger started has not ended; off, runs can overlap.
- `create_task` and `find_or_create_task` need `subject_column_id`.

---

## 5. Agents and runtimes

**Agent**: `name`, `title`, `icon`, `persona` (who it is), `communication_style`,
`principles`, `source` (`custom`, `bmad_import`). The three texts form the
agent's system prompt.

**Runtimes** — the CLI that executes a session: `claude_code`, `cursor_cli`,
`codex`, `gemini_cli`, `antigravity_cli`, `grok`, `kiro_cli`, `copilot_cli`, `opencode`. Each user connects
their own credentials per runtime; a step can pin any of them with
`required_agent_runtime`.

**Runners**: where a step's session runs instead of the hosted runtime. A runner is
a company's own (`scope: company`, visible to every project of the company,
managed by a company admin) or a project's own (managed by a company admin or the
project owner; any project member can read it). `runner_type` is `manual` (machines
an operator registers) or `coder` (environments the platform makes through a Coder
integration); `status` is `pending`, `connected`, `degraded`, `unreachable`,
`disabled` or `revoked`. A runner's `config` holds container options, validated per
type (`list_runner_types` gives the keys and their schema); its type and integration
cannot change after creation. `list_runners` (a project's usable runners with
`project_id`, a company's with `company_id`) gives the ids; `get_runner` reads one in
full and `list_runner_environments` its machines or environments. A step takes a
runner as `runner_id` (`create_workflow_step`, `update_workflow_step`), a run as
`runner_id` (`trigger_workflow`). Runner tools need the `external_runners` feature of
the company. Revoking or deleting a runner ends its running sessions; a machine's
registration token is minted in the browser, never over MCP.

---

## 6. Capabilities

**Tools.** Platform tools are defined in code and grouped by tag (board, chat,
azure_devops, coder, …); some appear only when their integration is connected.
Custom tools are project docker-image tools (`docker_image`, `command`,
`input_schema`, `required_config_items`). Prefer an MCP server for anything
external.

**Skills**: reusable instruction packs (SKILL.md) — `name`, `title`,
`description`, `content`, `origin` (`registry` from skills.sh, or `manual`).
`search_skill_registry` → `get_registry_skill` → `install_skill`, or
`create_skill`.

**MCP servers**: `name`, `description`, `transport` (`http`, `sse`, `stdio`),
`url` or `command` + `args`, `headers` / `env`, `auth_type` (`none`, `static`,
`oauth`), `credential_scope` (`shared`, or `per_user` — each user signs in), and
`enabled`. Servers installed from the connector catalog
(`search_connector_catalog` → `get_connector` → `install_connector`) remember
their connector and version. Header and env values reference secrets as
`config_item:NAME`.

**Repositories**: GitHub (App installation or personal access token), GitLab,
Azure DevOps or Bitbucket Cloud (the Aixle Flow app or an access token) through
an integration, or a public URL cloned read-only. Sessions holding a GitHub, GitLab or
Bitbucket repository get the `pull_request_*` tools. Fields:
`full_name`, `source_branch`, `purpose`, `description`, `is_private`.

**Config items**: `secret` (stored encrypted) or `variable`. Values are entered
by users in the UI and never returned by any tool.

**Integrations**: `github`, `gitlab`, `bitbucket`, `slack`, `teams`, `azure_devops`, `jira`, `coder`, `linear`, `youtrack`, `insights`, `cloud_access`, `google_workspace`.
Users connect them in the browser (`get_integration_setup_url`). Azure DevOps,
`jira`, `linear` and `youtrack` connections, GitHub Projects and GitLab issues map
their projects (Linear: teams) in as task trackers. `insights` is the company's
connection to Aixle Insights, made by a company admin with an Insights owner's
pairing code; each project then chooses to forward its agents' telemetry there.
`cloud_access` (Cloud access (OIDC), one per project) lets a project's workflow steps
assume IAM roles in the customer's AWS account, act as service accounts in the
customer's Google Cloud project (Workload Identity Federation) and act as Entra app
registrations or managed identities in the customer's Azure tenant (federated identity
credentials), with no stored key; anyone who can write to the project adds the roles, and a step gets only
the roles attached to it or to its workflow's base list. Each Google role carries its
OAuth scopes; an Azure role is trusted under its own subject, `azure-role:<id>`, and
allows draft test runs only when the role says so. A cloud role is production access:
attach only what the step needs.
`inherit_all_project_resources` never adds roles of any kind, and duplicating a
workflow into another project or exporting it as a template drops them.
`google_workspace` (one per company, set up by a company admin in Company settings →
Google Workspace) holds the company's own Google OAuth client. People connect their own
Workspace account with it under Profile → Connected accounts and allow it per project,
in their own tasks only; a step given the **Google as me** tool then gets the token of
the person whose task it is, for the mail, calendar and meetings permissions they granted.

**Assets**: project or company files. Board-task attachments are separate
files that live on the task.

---

## 7. How a step executes

```
/workspace/
├── outputs/          deliverables — collected as run assets
├── assets/           input files (read-only)
├── repo/<name>/      cloned repositories, authenticated git
├── pages/<id>/       the session's pages: page.md, content/, reviews/
└── references/       reference docs (builder sessions only)
```

**Files** in `assets/`: the workflow's `base_asset_ids` + the step's
`asset_ids` + files chosen when the run starts. Board-task attachments are not
mounted; the step agent lists them with `board_get_task_assets`.

**Repositories**: the run's own pick wins; otherwise the step's `repository_ids`
plus the workflow's `base_repository_ids`; only when nothing names one and
`inherit_all_project_resources` is on does the step get every project
repository. How the run started never changes this.

**Tools, skills, MCP servers**: workflow base + step (+ every project resource
with `inherit_all_project_resources`). A tool limit on a remote MCP server
(`mcp_tool_limits`) leaves the other tools out of the agent's tool list, and Flow's
MCP proxy refuses a call to one of them with an error; the session keeps the limits
it started with. The internal `aixle-tools` MCP server is
always connected. It serves the tools attached to the workflow's base or the step
(board, chat, Azure DevOps, Coder, `tracker_*` and custom tools among them) and the
plumbing every session gets: `finish_session`, `fail_session`, `list_sub_steps` and
`mark_sub_step`, plus `read_tool_result`, `get_config_item` and the page tools when what
they follow is attached. A connected integration, a repository, a tracker, a board task
or the event that started the run grants no tool.

**Secrets**: the step reads its config items with `get_config_item`; MCP
credentials are resolved from config items at launch, or for a remote server reached
through the MCP proxy, by the proxy on each request. The step cannot read an item only
such a server's headers name.

**AWS roles**: each role attached to the step or to the workflow's base list is a
named profile in `~/.aws/config`, holding credentials of an hour at most that the
platform fetches when the AWS SDK or CLI first asks for them. Pass `--profile <name>` or
`AWS_PROFILE=<name>`.

**Google roles**: `/workspace/.aixle/bin/aixle-google-token --role <name>` prints an
access token of an hour at most for a role attached to the step or to the workflow's
base list; pass it as `Authorization: Bearer …`, or to `gcloud --access-token-file`.
`--json` prints `{access_token, expires_in, token_type}`. A service account has no
mailbox and no Drive storage of its own: it creates files only in a Shared drive.

**Azure roles**: `/workspace/.aixle/bin/aixle-azure-token --role <name>` prints an
access token for Azure Resource Manager for a role attached to the step or to the
workflow's base list; `--resource graph|storage|keyvault|<uri>` picks another API and
`--json` prints `{access_token, expires_in, token_type, resource}`. For the Azure SDKs,
Terraform and `az`, `eval "$(… --env)"` writes the platform's signed token to a file and
sets `AZURE_CLIENT_ID`, `AZURE_TENANT_ID`, `AZURE_FEDERATED_TOKEN_FILE` and the `ARM_*`
equivalents; run it again when the role's lifetime runs out. `az` is not installed.

**Context**: the platform writes the agent's instructions file (CLAUDE.md,
AGENTS.md, GEMINI.md, … per runtime) with: the agent persona, session and
workspace facts, the step's instructions and sub-steps, earlier steps' notes,
the board task (board-triggered runs), available tools and resources, attached
config items, BMAD guidance when enabled, and — for unattended runs — the rule
that the session ends only through `finish_session` / `fail_session`.

**Between steps**: `finish_session`'s note and sub-step `data`/`note` reach later
steps; outputs become run assets; on board-triggered runs every step shares the
task, so tagged comments carry structured hand-offs.

---

## 8. Step-agent tools (inside a running step)

- Lifecycle: `finish_session(note)`, `fail_session(reason)`
- Sub-steps: `list_sub_steps`, `mark_sub_step`
- Board: `board_get_board_info`, `board_list_tasks`, `board_get_task`,
  `board_create_task`, `board_update_task`, `board_move_task`, `board_archive_task`,
  `board_add_comment`, `board_get_comments`, `board_manage_tags`,
  `board_attach_asset`, `board_get_task_assets`, `board_list_members`,
  `board_create_gate` (`on_pass` / `on_fail` name the columns the task moves to),
  `board_list_gates`
- Files: `promote_asset`, `share_asset`
- Pages (when the installation has a pages domain): `page_create`
  (a page from a workspace folder, or with no canvas, expiring in 30 days unless
  `expires_at` says another day or `never`; brings `page_publish`, which
  publishes the next version of a page the session may edit; on both,
  `shared_with_company: true` lists the page for the whole company, which a page agent
  may not do), `page_chat_enable`
  (turns a page's chat on, its page agent set up from this step), `request_review`
  (opens a review of a page; in an automatic step whose run has a board task it
  puts a review gate on the task, routed by `on_pass` / `on_fail`; elsewhere the
  routes are ignored), `review_complete` (interactive sessions: closes a review on the
  person's word). A page agent always has `page_reply` (`text`, `reply_to`, `canvas`, `app`,
  `reload_app`), `page_publish` for its page and `review_complete`, never `request_review` or
  `page_chat_enable`; a page with no setup step gives its agent only these
- Secrets: `get_config_item`
- Async tools: `read_tool_result`
- When connected: `chat_post_message`, `chat_read_thread`, `chat_update_message`,
  `chat_delete_message` (Slack or Teams),
  `azure_devops_*`, `coder_*`, `refresh_github_token`
- Email (attached to the step; only in a run an email started): `email_reply`
  (`text` in Markdown, sent formatted with a plain-text part; `files`,
  `reply_all`; only to the thread's participants, only when the sender is authenticated; at most 5 per run, 10 an
  hour per recipient, 500 a day per address; known secrets masked),
  `email_read_thread` (the thread's messages, oldest first, 30 by default, 50
  at most)
- Task trackers (the project needs a tracker; attached, or present without attaching in a run
  a tracker event started): `tracker_list`, `tracker_describe`,
  `tracker_search_issues`, `tracker_get_issue`, `tracker_list_comments`, `tracker_create_issue`,
  `tracker_update_issue`, `tracker_transition_issue`, `tracker_assign_issue`, `tracker_add_comment`,
  `tracker_link_task`, `tracker_list_attachments`, `tracker_download_attachments`,
  `tracker_attach_files`, `tracker_list_users` (Jira)
