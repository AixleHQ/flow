# MCP servers

The **Model Context Protocol** is how Aixle Flow gives agents tools.
Every agent session connects to one or more MCP servers; the tools they
expose become callable by the runtime.

## Internal vs custom

MCP servers come in two kinds:

| Kind       | Scope            | Example                                          |
| ---------- | ---------------- | ------------------------------------------------ |
| `internal` | none (platform)  | `aixle-tools` — always connected.                |
| `custom`   | Project          | Context7, Tavily, Playwright, any HTTP/stdio MCP. |

### `aixle-tools` (internal, always on)

Every session container is given the internal `aixle-tools` server. It
is reached over `streamable-http` at `Settings.mcp.server_url` (the
`MCP_SERVER_URL` env variable) and authenticated with a per-session
`X-Session-Key` header. It exposes:

- **Board tools** (`board_*`) — read and mutate the project's boards and
  tasks: get/list/create/update/move tasks, comments, assets, tags, and gates.
- **Progress tools** (`list_sub_steps`, `mark_sub_step`) — always served;
  outside a workflow step they answer that they are only available during
  workflow execution. Board tools are not automatic: attach them to the step.
- **Session lifecycle** (`finish_session`, `fail_session`) — how an agent
  signals it is done or has failed.

These are modelled as platform `Tool` records, not user config — see
[Tools](tools.md).

### Custom servers

Add custom MCP servers under **Project → Connectors**, by hand or from the
public connector catalog. They resolve additively into a session alongside
the internal server (see [resource resolution](tools.md#resource-resolution)).

## Personal MCP (connect your own agent)

You can point your own agent (Claude, Claude Code, Codex, Cursor, any MCP
client) at Aixle directly — no session, no container. It acts as your own
Aixle account, so the agent can list projects, build workflows, run them and
work the board for you. Clients register the server under the name `flow`,
so its tools appear as `mcp__flow__list_projects` and so on.

There are two ways to connect: sign in (OAuth), or a personal token. Both
start from the server URL on **Profile → MCP**:
`https://<your-aixle-host>/mcp`, or the address an operator sets in
`MCP_PUBLIC_SERVER_URL`.

### Sign in

A client that supports MCP sign-in needs only the server URL. It sends you to
Aixle to allow access — you sign in if needed, and the consent screen names
the app, the companies it will reach and where your browser goes next — and
keeps its own tokens from then on.

- **Claude, Claude Desktop, Cowork:** add the URL as a custom connector
  (**Customize → Connectors → Add custom connector**). On a Team or Enterprise
  plan an owner adds it once for the organization (**Organization settings →
  Connectors**), and each member connects with their own Aixle account.
  Claude's servers must be able to reach your Aixle host.
- **Claude Code:** `claude mcp add flow --transport http https://<your-aixle-host>/mcp`,
  then `/mcp` to sign in.
- ChatGPT, VS Code and other clients that sign in work the same way.

An app reaches the companies whose sign-in policy the browser session you
allowed it from satisfies. A company that requires another sign-in method —
your company's SSO, say — is listed on the consent screen with a link that signs
you in with that method and brings you back, so the app reaches it too.
**Connected apps** on the same tab lists every app and disconnects each one on
its own. How the authorization server works:
[design/mcp-oauth-server.md](../design/mcp-oauth-server.md).

### Personal token

For clients that cannot sign in, **Create token** on **Profile → MCP** gives
you an `amcp_` token and, alongside it, the ways to install the server:

```
claude mcp add flow --transport http https://<your-aixle-host>/mcp \
  --header "Authorization: Bearer amcp_…"
```

For Codex, which reads a bearer token only from an environment variable:

```
export FLOW_MCP_TOKEN="amcp_…"
codex mcp add flow --url https://<your-aixle-host>/mcp --bearer-token-env-var FLOW_MCP_TOKEN
```

Keep the `export` in your shell profile — Codex reads the variable every
time it starts the server.

The same tab has an **Add to Cursor** button — a
`cursor://anysphere.cursor-deeplink/mcp/install` link carrying the URL and
the bearer header — and a **Copy JSON** action for any other client's
`mcp.json`. All of these carry the token, so they are only offered while it
is on screen — it is stored as a digest and shown exactly once.

Regenerating the token revokes the old one at once. **Disable all MCP
access** ends the token and every connected app.

Aixle's own apps, such as Aixle Work, sign in with your Aixle account rather
than connect to this server, and are listed under **Profile → Security →
Signed-in apps**, where you sign them out. They use this server too, within the
tools you turned on above; **Disable all MCP access** takes it away from them
and keeps them signed in.

### What the server covers

This server is **session-less** and grants **exactly your own access
level** — every action runs through the same permission checks as the UI,
across every company you are an active member of, so you can only do in a
project what you could do by hand. There is no "current project": tools take
an explicit `project_id`. It exposes the things you do in the app: list your
companies and projects, manage board tasks, columns and gates, build and run
workflows (steps, sub-steps, triggers, runs), manage agents, custom tools,
skills, MCP servers, config items and repositories, and update project
settings.

The server also documents itself, so a client does not have to guess. Each
surface has its own reader: the model, or you.

| Surface | For | Name | What it carries |
| --- | --- | --- | --- |
| `instructions` | the model, every connection | — | Sent when a client connects, so it is in the model's context from the start: the entity model, the rules that prevent damage (read before write, id lists are replaced wholesale, confirm destructive calls), and which guide to read for which task. |
| skill | the model, on demand | `skill://setup-project/SKILL.md` | A project from nothing to a running workflow: company, integrations, repositories, config items, tools/skills/MCP servers, agents, board, workflow, trigger. |
| skill | the model, on demand | `skill://build-workflow/SKILL.md` | Workflow concepts and the order to call the workflow tools. |
| skill | the model, on demand | `skill://author-step/SKILL.md` | How to write a step an agent can actually run. |
| skill | the model, on demand | `skill://publish-template/SKILL.md` | How to turn a working project, or some of its resources, into a template: for the company, an agency, or the public catalog by pull request. |
| resource | the model, on demand | `aixle://reference/system` | `references/aixle-system-reference.md`: the full platform reference. |
| prompt | you, as commands | `debug_run`, `review_workflow`, `my_tasks` | Commands that start a task: each fetches the live data it needs, with your permissions, before your agent reads a word. See [Commands](#commands). |
| prompt | you, as a command | `tool_catalog` | Every tool the server serves, grouped by area — generated from the live registry, so it cannot drift. |

The skills follow the MCP Skills extension (`io.modelcontextprotocol/skills`):
the server declares it, answers `skills/list` and `skills/get`, and serves
each `SKILL.md` as a resource. Claude Code lists them as commands as well
(`/flow:setup-project`) and loads one when a task calls for it. A client
without the extension still sees every `SKILL.md` as an ordinary resource:
Codex, which never asks a server for its prompts, reads the guides and the
reference that way.

#### Commands

The server's prompts are commands for you, not for your agent: Claude Code
lists each one as `/flow:<name> (MCP)`. A command fetches what its task needs
through the same tools your agent calls, as you, so it shows only what you
could open yourself, with secrets masked as the tools mask them.

| Command | Example | What it does |
| --- | --- | --- |
| `debug_run` | `/flow:debug_run 4821` | Loads the run, each step's state, timings, retries and error, and the log tail of the step that failed or is still running, then asks your agent for the cause and a fix. It asks you before retrying, skipping, cancelling or stopping anything. |
| `review_workflow` | `/flow:review_workflow 312` | Loads the workflow with its step instructions and what `validate_workflow` finds, then asks for a step-by-step review against the step-writing guide. Changes are proposed as a draft and applied only when you say so. |
| `my_tasks` | `/flow:my_tasks` | Lists the board tasks assigned to you, directly or through a team, in every company you belong to (or in one project: `/flow:my_tasks 57`), and asks what to pick up next. Changes nothing. |
| `tool_catalog` | `/flow:tool_catalog` | Every tool the server serves you, grouped by area. |

An id can be written `4821` or `#4821`, and a client that completes arguments
offers the ids you can reach. A command disappears when you switch off a tool
it reads through on **Profile → MCP** (`get_session_log` for `debug_run`).

The guides that used to be commands (`setup_project`, `build_workflow`,
`author_step`, `publish_template`) are skills now: `/flow:setup-project` and
so on in Claude Code. Codex does not show prompts, so the commands are not
available there; the guides still reach it as resources.

Implementation: `Tools::PersonalMCPRequestHandler` wires the server,
`Tools::PersonalMCPGuides` holds the text, and the tools are the
registry's `audience :user` definitions (`app/services/personal_tools/`).

Starting from an empty project works end to end: a new project has no
board until `setup_board` creates one from a preset (`simple_kanban`,
`dev_team`, `full_sdlc`), and everything else on the board follows from
there. `list_boards`, `create_board`, `update_board` and `delete_board` then
add and shape more boards over the project's columns; a tool that changes one
board's layout takes `board` (its key) once there is more than one.

`update_board_comment` edits a comment on the same terms as the board: only
your own, and only within 3 hours of posting it. A comment an agent wrote in a
session stays as it is. `add_board_comment`, `list_board_comments` and
`update_board_comment` return each comment's `url`, the link that opens the task
on that comment. A comment asks someone with an [@mention](board.md#asking-someone-in-a-comment),
`@[Ana Ruiz](user:12)` or `@[Design](team:3)`, and `list_mentions` lists the
questions still waiting on each person, for a status report. `add_board_comment`
with `reply_to` (a comment's id) replies in that comment's thread, and a reply
from the person asked answers what the thread asked them. `answer_mention`
marks one answered, as the **Mark answered** button does: for the person asked,
their team or whoever asked.

Files go onto a task without passing through the agent's context:
`create_task_asset_upload` returns an upload URL valid for an hour, the
agent PUTs the file to it (for example `curl -T screenshot.png '<url>'`),
and `attach_task_asset` attaches it, as an upload in the UI would. Short
text — notes, a log, JSON — goes straight into `attach_task_asset`'s
`content`.

A custom tool can be set up the same way, files included. `get_custom_tool`
returns one in full: image, command, schema, the config items it needs (and
any of them the project lacks), its files and whether sessions are served it.
For a binary, `create_tool_file_upload` returns an upload URL for a path under
`/workspace/`; after the PUT, its `upload_id` goes into `create_custom_tool`'s
or `update_custom_tool`'s `files`. A text file goes there as `content`, and
`remove: true` drops a file; the files a call does not name stay as they are.
`required_config_items` replaces the tool's list.

A workflow built this way can be wired up end to end: `create_workflow_trigger`
attaches a board column, a Slack or Teams message, a cron schedule, an
inbound webhook, a tracker event, a pull request event or an email (kind
`email`, which gets its own address), so the workflow
launches on its own rather than only on a button. When a run misbehaves,
`get_step_run` returns that step's error, retry history and
container-session diagnostics — the same detail the run page shows.

`list_sessions` and `list_workflow_runs` filter, sort and page like the
**Sessions & Runs** list. Sessions filter by company, project, status, kind
(agent session or workflow step), agent, owner, workflow, prompt text and
creation dates; runs by workflow, board task (`task_number`), status, who
started them, agent, workflow name and creation dates. Both sort by date, cost, tokens or duration and return
one page at a time (`limit`, `offset`, with `total` and `has_more`). A run's row
carries its tokens and cost, summed over its steps, and the board task it was
started for (`task_number`, `task_title`, as `get_workflow_run` also returns);
`list_sessions` adds
`totals` over every matching session. To find which sessions spent the most
tokens last week, pass `state: "all"`, `created_from` / `created_until` and
`sort: "total_tokens"`. A session its owner keeps private is listed and counted
as in Sessions & Runs, with `viewable` false and without its error; its log stays
closed, and a search of prompt text never matches it.

`get_session_log_full` returns a finished session's whole stored log, without
ANSI sequences, as a `download_url` valid for 15 minutes (fetch it with
`curl -sS -o session.log '<url>'`), with its size and line count. A session that
is still running has no stored log yet and is refused: `get_session_log` reads
its live tail, up to 2000 lines.

The project's task fields are covered too: `list_board_fields`,
`create_board_field`, `update_board_field` and `delete_board_field` define them,
`get_board_task` and `list_board_tasks` return each task's `fields`, and
`create_board_task` and `update_board_task` set them (`null` clears one).
`list_board_tasks` also filters by them: `{"start_date": {"lte": "2026-12-31"}}`.
The value rules and operators are under [Board](board.md#task-fields).

Teams are covered too: `list_project_teams`, `create_project_team`,
`update_project_team` and `delete_project_team` manage a project's teams;
`create_board_task` and `update_board_task` take `assignee_team_id`, and
`create_workflow_trigger` and `update_workflow_trigger` take `run_as_team_id`,
so a trigger built over MCP can run as a team from the start.

Runners are covered too. `list_runner_types`, `list_runners`, `get_runner` and
`list_runner_environments` read them; `create_runner`, `update_runner`,
`disable_runner`, `enable_runner`, `check_runner`, `add_runner_machine`,
`revoke_runner`, `delete_runner` and `revoke_runner_environment` manage them, under
the same rules as the runner pages and only where the company has external runners
on. Each takes a `project_id` or a `company_id`. A machine's registration token is
never returned: `add_runner_machine` gives the runner's page, where you press
**Add machine**.

### Choosing which tools it serves

The **Tools** card on **Profile → MCP** lists every tool the server can
offer, grouped the way the `tool_catalog` prompt groups them. Unchecking the
ones you never use keeps their schemas out of your agent's context, and the
`tool_catalog` prompt then describes exactly the remaining set. It is not a
permission boundary — the token and every connected app always run as you,
with your access level — just a smaller surface.

Leaving everything checked is stored as "all tools", so tools added in a
later release arrive switched on. A client picks up a change on its next
connection.

## Transports

| Transport | When to use                                                    |
| --------- | -------------------------------------------------------------- |
| `http`    | Server reachable over HTTP. Most managed MCP servers use this. |
| `sse`     | Server-Sent Events — for long-lived tool calls with streaming. |
| `stdio`   | Local subprocess — server is invoked via a `command`.          |

For `stdio`, set `command` (e.g. `npx @playwright/mcp --headless`); the
platform splits it into executable + args. For `http`/`sse`, set `url`.

A package launched through `npx`, `uvx` or `pipx run` must name an exact release
(`name@1.2.3` for npm, `name==1.2.3` for PyPI). Without one, every session would
install whatever was published last (`@playwright/mcp` is the exception: every
session runs the version baked into the agent image). A catalog connector whose registry entry says
`latest` is pinned to the release that is current when you install it. To move
to a newer release, edit the server's command, or install the connector again.

## Credentials (Config Items)

Header and env values can hold a secret directly, or reference a **Config
Item** as `config_item:NAME` (e.g. `Bearer config_item:SENTRY_TOKEN`), which
is resolved at session start. Prefer the reference: the secret then lives in
one place, and rotating it needs no edit to the server.

- Values are encrypted at rest. The UI, the admin panel and the MCP tools show
  which keys are set, never their values.
- A referenced Config Item is attached to every session the server is attached
  to. For a remote server reached through Flow's MCP proxy, the proxy adds the
  value to each request, and the value never reaches the container: the agent
  cannot read the item with `get_config_item` unless it is attached to the step
  or the workflow too. For any other server the value reaches the container only
  inside that server's config, each delivery is recorded in the item's access
  log (`config_item_accesses`, channel `mcp_config`), and the value is redacted
  from the session's logs like any other session secret.
- Values belong to the address they were entered for. Changing a server's
  origin (`http`/`sse`) or its command line (`stdio`) clears every stored
  header and env value and disconnects its OAuth connections — enter them
  again in the same save or afterwards. A new path on the same origin, or
  switching between `http` and `sse`, keeps them. An OAuth credential is only
  ever sent to the origin it was issued for.

If an agent can't reach a server, the usual cause is a missing Config Item, a
server whose address changed and was never given its credentials back, or the
wrong `transport`.

## OAuth servers

With **Auth type: OAuth 2.1** the platform discovers the server's authorization
server (RFC 9728, then RFC 8414) and registers itself there, or uses a client
an operator registered by hand when the server does not allow that.

- Discovery refuses metadata that does not describe the server it came from: a
  protected resource on another origin or outside the server's path, an issuer
  other than the one the metadata was fetched for, or a consent page on a site
  that is neither the issuer's nor the MCP server's.
- A **shared** credential is one connection the whole project acts as, so
  connecting or reconnecting it needs edit rights on the project's MCP
  servers. A **per-user** credential is each member's own account; any member
  who can use the server can connect it.
- Every credential records who connected it, and is only ever sent to the
  origin it was issued for.

## Limiting a step to some tools

A step, a workflow's base list or an interactive session can limit a remote MCP
server to some of its tools, for example only the tools that read. Flow
enforces the limit: each session reaches its remote servers through Flow's MCP
proxy, which leaves the other tools out of the agent's tool list and refuses a
call to one of them. The agent never holds the server's credential, so it has no
other way to reach the server: a config item the server's headers name is filled
in by the proxy, and the agent cannot read it with `get_config_item`. Attach that
item to the step or the workflow as well only if the step needs it for something
else: the agent can then read it, and use it to reach the server around the limit.

- Each server under **MCP Servers** has a row that says what it may call: in
  the step editor, on the workflow's **Base Resources**, and in a new session.
  Press **Limit** (or **Edit**) on the row, choose **Only the tools I pick** and
  tick the tools. Each tool shows its description; **Picked** shows only the
  tools you ticked.
- The picker offers the tool list Flow last read from the server. Its refresh
  button (**Read the tool list** while Flow knows no list) asks the server now,
  with the credential a session would use: your own connection for a per-user
  OAuth server, the project's for a shared one. Connecting an OAuth server
  offers **Also read its tool list**, ticked by default. Flow reads the list
  only when someone asks, never in the background.
- Without a list, choose **Type tool names instead** and type the names as the
  server gives them (`search_issues`, not `mcp__sentry__search_issues`), or have
  an agent that has the server fill the limit through your personal MCP:
  `update_workflow_step` takes `mcp_tool_limits`, `update_workflow` takes
  `base_mcp_tool_limits`.
- A step's limit narrows the workflow's: the step may call only a tool both
  allow. A server neither limits gets every tool. With no tool picked, the step
  gets none of the server's tools.
- A session keeps the limits it started with. A change applies from the next
  session.
- A refused call returns an error that tells the agent not to work around it.
  Say in the step's instructions what the agent does then, for example: report
  the refusal and stop.
- Only a server on the `http` transport takes a limit. A `stdio` server runs
  inside the agent's container, next to its credential, so Flow cannot limit
  it: host it as a remote server instead. A legacy `sse` server takes none
  either. The row of such a server says it can't be limited.
- A server that had a limit and has moved off `http` since is left out of the
  step's sessions, so agents don't get it at all. Its row says so: remove the
  limit, or move the server back to `http`.
- Limits stay with the step: saving a server list keeps the limit of every
  server that stays on it, and duplicates, drafts, reverts and templates carry
  them.
- A deployment that runs no MCP proxy (`MCP_PROXY_URL` unset) leaves a limited
  server out of the session altogether rather than give it every tool.

## URL safety

Custom HTTP/SSE servers are validated against SSRF: the URL must be
`http`/`https`, and it cannot point at `localhost`, cloud metadata
endpoints, or private / loopback / link-local addresses (including
hostnames that resolve to them).

## See also

- [Tools](tools.md) — what the tools themselves are and how they execute.
- [Integrations](integrations.md) — Git hosts, OAuth sign-in, webhooks.
- [Runtimes](runtimes.md) — which runtimes speak MCP.
