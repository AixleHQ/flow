# Tools

A **Tool** is a callable an agent can invoke during a session. Tools are
delivered to the runtime over MCP (see [MCP servers](/docs/mcp)); this page
covers what a tool is, who owns it, where it runs, and how it ends up
available to an agent.

## Platform tools vs custom tools

Every tool is one of two things:

| | Platform tool | Custom tool |
| --- | --- | --- |
| Owned by | Aixle (built in) | your project |
| Created | ships with the platform | in the UI or over the personal MCP |
| Runs in | the Aixle process (fast) or a container | a Docker container you specify |
| Managed where | nothing to manage — always current | **Project → Wrappers** |

The rule of thumb: **platform behaviour comes built in; custom tools are
your own code in a container.** You never seed or register a platform
tool — it is always there and always up to date.

## Where a tool runs

| Mode | Runs in | Characteristics |
| --- | --- | --- |
| In-process (`app`) | the Aixle process | synchronous, fast (board edits, workflow control, session lifecycle) |
| Container (`container`) | a Docker container via Temporal | asynchronous, isolated, long-running (up to 1 hour) |

A container tool returns an execution id immediately; the container runs in
the background and the agent reads the result back with `read_tool_result`.

## Built-in tools

The most visible built-ins are the **board tools**, plus workflow-control
and lifecycle tools. A board tool that acts on one task takes either its
`#N` board number (`task_number`) or its internal id (`task_id`);
`board_manage_tags` takes the internal id only:

| Tool | Purpose |
| --- | --- |
| `board_get_board_info` | Return every board of the project with its key and columns in order, the columns on no board, and the project's task fields (key, type, choices). |
| `board_list_tasks` | List a page of the project's tasks (no descriptions), searched by title or `#N`, filtered by board (`board`, its key) / column / tag / type / assignee and by task field values (`fields`). Archived tasks only with `include_archived`. |
| `board_get_task` | Full details for a task (the workflow's bound task when neither is given). |
| `board_create_task` | Create a task in the column it names (`column_name`, required: left out, the answer lists every board and its columns), optionally assigned to a person (`assignee_id`) or a team (`assignee_team_id`), and with task field values (`fields`). With `board`, the column must be on that board. A task created in a column with an automatic workflow starts that workflow. |
| `board_update_task` | Update title, description, priority, tags, type, task field values (`fields`), or assignee — a person (`assignee_id`) or a team (`assignee_team_id`); `unassign` clears either. |
| `board_list_members` | List the project's people and teams, with the ids a task can be assigned to. |
| `board_move_task` | Move a task to another column of the project by name, optionally to a `position` in it (0 = top; bottom by default). With `board`, the column must be on that board. The move is recorded with the step's run, which the task's Journey shows. When the column's automatic workflow did not start, `column_workflow` in the result says why. A page agent moves its page's own task only. |
| `board_archive_task` | Archive a task, or unarchive it with `archived: false`. The board feed shows the session's agent as who did it. |
| `board_add_comment` / `board_get_comments` | Add or read comments (Markdown). A comment asks a member or a team with `@[Name](user:<id>)` or `@[Name](team:<id>)`; `reply_to` (a comment's id) puts it in that comment's thread. Each comment read carries its `parent_id` (the comment that starts its thread) and its `mentions`, with whether each is answered. |
| `board_list_mentions` | The questions the board's comments ask, oldest first: who each one waits on, the task, the text and the comment's link. Open ones unless `state` says otherwise; filter by person, team or task. |
| `board_answer_mention` | Mark a question answered that was answered outside the task (in Slack, say), by its id from `board_list_mentions` or `board_get_comments`. It leaves the Inbox of whoever was asked, and names the agent as the one who answered. |
| `board_attach_asset` / `board_get_task_assets` | Attach or list task files. |
| `board_manage_tags` | Add or remove a tag on a task or comment. |
| `board_create_gate` | Create a CI gate on a task, so its column's auto-workflow won't fire until the gate resolves (e.g. `github_checks_completed`). `on_pass` / `on_fail` name the column the task moves to when it passes, or when it fails or goes stale; with no column named, the column's workflow runs again. |
| `board_list_gates` | List a task's gates, CI and review, with the CI verdict each holds so far and its `on_pass` / `on_fail` columns. |
| `board_list_activity` | The project's activity feed (with `board`, the activity of that board's columns and of no task): column moves (from and to), comments, archiving, files, Waits and workflow starts and ends, with the actor's type and name. Filter by event types, task (number or id), a `from` / `until` window, the column a `task_moved` went to (it keeps only `task_moved` events, so with `event_types` that leave out `task_moved` it returns no rows) and the actor type; page with `limit` / `offset`, newest or oldest first. Tag: **Board supervision**. |
| `board_get_task_analytics` | What the task's **Analytics** tab shows: cost, token and time totals, Waits, the breakdown by workflow, and tool usage by workflow and step. Tag: **Board supervision**. |
| `board_get_task_runs` | Every workflow run of a task, newest first and paged: workflow, state, start, end, duration, cost, error, and each step run with its retries, error and session id. Tag: **Board supervision**. |
| `session_list` | List the project's sessions with their owner, step, times, tokens and cost: active ones, newest first, unless asked otherwise. Filter by `state` (`active`, `finished`, `failed`, `all`) and by creation day with `created_from` / `created_until`, `sort` by date, cost, tokens or duration, and page with `limit` (up to 100) / `offset`, with `total` and `has_more` in the answer. A session its owner keeps private is listed and counted too, with `viewable` false and without its error. Tag: **Session supervision**. |
| `session_log` | Read the tail of one of the project's sessions (default 20 lines, up to 2000). A session its owner keeps private is not found. Tag: **Session supervision**. |
| `session_log_full` | Write a finished session's whole stored log, without ANSI sequences, to `/workspace/session-logs/session-<id>.log` and return the path, size and line count. A session that is still running is refused: read its live tail with `session_log`. Tag: **Session supervision**. |
| `list_sub_steps` / `mark_sub_step` | Track progress within a step. |
| `finish_session` / `fail_session` | Signal a session done or failed. Interactive sessions have them too: a person can tell one to finish when it is done. |
| `read_tool_result` | Fetch the result of an async container tool. |
| `page_create` / `page_publish` | Make a page, from a folder of files or with no canvas, and publish a folder as a page's next version (`page_publish` comes with `page_create` or a page to edit, and cannot be attached on its own; see [Pages and reviews](/docs/pages)). |
| `request_review` / `review_complete` | Open a review of a page (in an automatic step, `on_pass` / `on_fail` name where the task goes on the verdict); close the open review on the session's person's word (interactive sessions only; an interactive session given `request_review` gets `review_complete` with it). Every page's agent also has `review_complete`, to close its page's review when someone in the chat says so. A verdict on an older version of the page needs `confirm_older_version`. |
| `page_chat_enable` | Turn a page's chat on, its page agent set up from this step (workflow steps only). |
| `page_reply` | A page agent's answer: `text` (Markdown for the chat), `reply_to` to answer one message under it, `canvas: true` to publish its content folder as the next version, `app: true` / `false` to open or close the page's **App** tab, `reload_app: true` to reload it for everyone. `app` or `reload_app` without `text` posts nothing in the chat. Page agents only; not attachable ([Pages and reviews](/docs/pages#how-the-agent-answers)). |

Messaging tools answer where a run came from. The `chat_*` tools post to Slack
and Microsoft Teams (see [Slack](/docs/slack)). `email_reply` and `email_read_thread`
answer an email and read its thread, in a run an email started (see
[Email triggers](/docs/email-triggers)). Neither set is attached on its own: give them to the
step that should reply.

### Archived tasks

Archiving a task hides it from the board, and `board_list_tasks` leaves it out
the same way. A step archives or unarchives a task with `board_archive_task`.
To see archived tasks, pass `include_archived: true`. The page then
lists archived and active tasks together, and each row's `archived` field
(`true` or `false`) tells them apart. Search, column, tag and the other filters
still apply. This call lists the Done column with its archived tasks:

```json
{ "column_name": "Done", "include_archived": true }
```

There is no switch for archived tasks only: keep the rows whose `archived` is
`true`. `board_get_task` reads an archived task by its `#N` or id without the
flag.

The personal MCP server's `list_board_tasks` works the same way, with the column
given as `column_id`. It no longer takes the old `archived` parameter; use
`include_archived`.

## Custom tools

Create custom tools under **Project → Wrappers** (**Add wrapper**). A custom
tool needs a Docker image and a `name` that is unique within its project, in
lowercase letters, digits and underscores. It runs in a container, receives
your parameters, and its output becomes a tool result the agent reads back
with `read_tool_result`.

A tool receives the parameters its input schema lists under `properties`, and
no others:
`repository_id` and `BRANCH`, which Flow resolves itself, are the only ones it
gets undeclared. Each arrives as an environment variable named after it in upper
case (`range` is `$RANGE`), and `{{range}}` in the command stands for the same
value. The shell that runs the command never parses a value as part of it.
This does not cover code the command hands to another interpreter: in
`sh -c '… {{range}}'`, `eval` or `python -c`, the value becomes part of that
code. Read the variable there instead: `sh -c 'echo "$RANGE"'`, or
`os.environ["RANGE"]` in Python. Like any variable it is still split into words, and file patterns in it
expand, unless it is quoted, so write `"{{range}}"`. In a command with a
here-document, `$(…)` or backticks, `{{range}}` takes only a plain word (letters,
digits and `@%+=:,./_-`), and a call with anything else fails; write `"$RANGE"`
there instead.

The tool's files are written under `/workspace` before the command starts. Where
Aixle runs containers on Kubernetes they are written by the user the image runs
as, so an image whose `USER` is not root has to own that folder:
`RUN mkdir -p /workspace && chown <user> /workspace`. Otherwise the call fails
with `Permission denied` and the name of the file.

The result is what the container prints to stdout, and when that is valid JSON
the agent also gets it parsed (`result_data_url`). Where Aixle runs containers
on Kubernetes, as a deployment serving several companies does, the container's
stderr comes back inside stdout, line by line in the order it was written, and
the result's stderr is empty; on Docker the two stay apart. So a tool that
returns data, such as CSV or JSON, prints nothing but that data on a run that
succeeds, not even progress lines on stderr, and reports a failure on stderr
with a non-zero exit code.

Because a custom tool's name, description and schema are shown to the agent
alongside built-in tools, Aixle validates them on save: the name can't
collide with a built-in tool or use the reserved `mcp__` namespace, the
input schema must be a valid JSON Schema with `type: object` at its root and an
object for each parameter under `properties`, and the image is pinned so a
moving tag can't swap the code out from under you. The definition and the tool's files are
pinned the same way: a change written past Aixle (straight into the database)
hides the tool from sessions until it is saved again, and a binary file whose
stored bytes no longer match the SHA-256 taken at upload does not run.

## How tools become available

A session gets the tools attached to it, and the few it needs to work at all.
For a given session Aixle assembles:

1. **What was attached**: the tools picked on the workflow (its base tools), on
   the step, or on the session itself. *Manual.*
2. **Plumbing the session needs**: *automatic*:
   - `finish_session` / `fail_session` and `list_sub_steps` / `mark_sub_step`, in
     every session, interactive ones too;
   - `read_tool_result` when a container tool is attached;
   - `get_config_item` when a config item is attached;
   - for pages: `page_reply` in a page's agent, `page_publish` with a page to edit
     or with `page_create`, and `review_complete` in a page's agent or in an
     interactive session given `request_review`.

Nothing else comes on its own. A board task, a connected integration, an attached
repository or a tracker grants no tool, and a session with no custom tool attached
gets none of the project's. Attach the board tools to a step that works on its
task, the `coder_*` tools to a step that uses a Coder workspace, and each custom
tool to the steps that call it.

### Resource resolution

For a workflow step, what is attached is computed by **adding** three
layers — there is no subtraction layer, so build narrowly and add up:

1. The workflow's base resources (`base_tool_ids` and the like).
2. The step's own resources.
3. The project's resources, if the workflow sets `inherit_all_project_resources`.

Duplicates are dropped. Skills and MCP servers resolve the same way.
Repositories do not: a pick on the run, the workflow's base or the step is
the whole set, and the project's repositories are used only when none of
them names one.

### Integration gating

A tool that needs an integration only appears once that integration is
connected: `chat_post_message` is hidden until Slack or Microsoft Teams is connected for the
project; the Coder tools appear only with an active Coder integration. If an
agent calls a tool whose integration isn't connected, it gets a clear
message telling it (and you) to connect it in **Project Settings →
Integrations** — nothing is silently dropped.

## Tool groups in the picker

In the workflow builder, related tools are offered as a single group instead
of a long flat list. Selecting **Board management** attaches every board tool
at once — you don't tick each one. Custom tools and ungrouped tools are still
listed individually. Grouping is presentation only; the step still stores the
individual tools.

## Personal MCP

You can also connect your own AI agent (Claude Code, Cursor, …) to Aixle
directly, without a session, by signing in or with a personal token from
your profile — it gets exactly your access level. See [MCP servers](/docs/mcp).

## See also

- [MCP servers](/docs/mcp) — the transport that delivers tools, and the personal token.
- [Agents](/docs/agents) — how tools fit into the assembled session context.
- [Workflows](/docs/workflows) — attaching tools to steps.
- [Integrations](/docs/integrations) — connecting Slack, Coder, GitHub and more.
