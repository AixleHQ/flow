# Board

Each project has exactly one Board. A Board is a column-ordered Kanban
where every card represents a unit of work — and where automation lives.

## Anatomy

| Concept             | What it is                                                       |
| ------------------- | ---------------------------------------------------------------- |
| **Column**          | A named, ordered stage (e.g. *In Progress*, *Code Review*).       |
| **Task**            | A card with title, description (markdown), type, priority, tags. |
| **Subtask**         | One level of nesting (epic → story).                              |
| **Comment**         | Threaded discussion; agents can tag comments (`code_review`, `qa_report`). |
| **Asset**           | File attached to a task; the agent fetches it with `board_get_task_assets` (not mounted in the container). |
| **Gate**            | External blocker — e.g. waiting for a GitHub PR check.            |
| **Activity log**    | Immutable event stream — every move, comment, run.                |

## Column → Workflow Bindings

This is the board-native trigger. Each column can have **at most one**
`ColumnWorkflowBinding`. It's one of several trigger sources — for schedules,
Slack and webhooks (and the full model), see
[Triggers and Gates](/docs/triggers-and-gates).

| Field             | Purpose                                                                |
| ----------------- | ---------------------------------------------------------------------- |
| `workflow_id`     | Which workflow to run when a card enters the column.                   |
| `trigger_mode`    | `manual` (a button in the UI) or `auto` (fires on card entry).         |
| `cooldown_seconds`| Minimum gap between two auto-triggers of the same card (default `5`).  |

When a card enters a bound column in auto mode and:

- there is **no pending Gate** on the card, **and**
- the same card did not set off this binding within the last `cooldown_seconds`,

a new non-interactive `WorkflowRun` starts. The agent reads the card
title, description, comments, and attached assets as context.

A run already active on the card does not hold the new one back: a card that
enters a bound column while an earlier run of it is still going starts a second
run, and the earlier one keeps running.

Nobody is at the terminal when a column starts a run on its own, so a column in
`auto` mode takes only a workflow whose every step has auto-run on. Saving one
with a step that has it off is refused, and the error names the step; switch the
step's auto-run on or make the trigger `manual`. If a step's auto-run is turned
off after the trigger was set up, the card gets a comment saying why its run did
not start.

## Presets

The first time you open a new project's board, pick one of three column presets:

| Preset          | Columns                                                                                                |
| --------------- | ------------------------------------------------------------------------------------------------------ |
| `simple_kanban` | Backlog → In Progress → Done                                                                            |
| `dev_team`      | Backlog → Tech Design → Implementation → Code Review → QA → Ready for Release → Done                   |
| `full_sdlc`     | A full 19-column SDLC layout from Design through Release                                                |

Each preset column has a `purpose` field — a short description that
gets injected into the agent's context so it knows what "Code Review"
means in your team.

Over the personal MCP server the same choice is the `setup_board` tool —
a project created there has no board until it runs.

## Tasks and agents — what context the agent sees

When a board-triggered workflow run starts, the agent receives:

- Task title, number, internal id, column, priority, tags and assignee.
- For a subtask, its parent epic's number, title and internal id.
- The complete description when it is at most 1,500 characters; otherwise a
  pointer to read it with `board_get_task`, without a truncated copy.
- A pointer to the task's comments. They are not copied into the context; the
  agent reads them with `board_get_comments` (`author_type: "human"` for people's
  comments).
- Board column names, with the current column marked.

The epic's description and comments, its other subtasks and their comments are
not in the context. When a step depends on them, say so in its instructions:
`board_get_task` and `board_get_comments` read the epic, and
`board_list_tasks(parent_task_id: …)` lists its subtasks. Linking a task to an
epic does not order their runs or share their branches: if a subtask builds on
another one's PR, name that PR.

The task's attachments are available through `board_get_task_assets` (they are
not mounted in the container).

This is the **BoardContext** builder — one of the layers in the agent
context stack. See [How context is built](/docs/agents#how-context-is-built)
for the full stack.

## Task IDs

Every task has a numeric id that is stable for its lifetime. It appears next to
the task title on the card, in collapsed-column chips (hover to see), and in the
detail drawer header. Clicking `#42` copies the number to the clipboard.

Every task also has a page of its own at `/company/<company>/projects/<project>/tasks/42`.
**Open as page** (↗ in the drawer header) goes there, and **Copy link** copies
that address — the one to share or to keep in release notes. The page has the
drawer's tabs, with the properties beside the description, and still opens once
the task is archived.

A comment has a link of its own: **Copy link** under the comment copies the task
page's address with `#comment-<id>` on the end. The link opens the task on the
**Comments** tab, scrolled to that comment and highlighted; if the comment has
since been deleted, the tab says so. Agents get the same link as `url` from
`board_add_comment` and `board_get_comments`, so a step can post it to Slack, and
a new-comment notice in the Inbox opens on its comment.

**Reply** under a comment opens a box under it, and the reply goes into that
comment's thread. Threads are one level deep: a reply to a reply joins the same
thread. Threads are listed newest first, and the replies in each oldest first,
as a conversation reads. A comment that has replies can be edited but not
deleted. Agents reply with `reply_to` on `board_add_comment` (`add_board_comment`
over MCP), and `board_get_comments` and `list_board_comments` give each reply's
`parent_id`, the comment that starts its thread.

### Asking someone in a comment

Type `@` in a comment to ask a project member or a project team. The list
offers the project's people and teams whose names start with what you type,
the matching letters marked; pick one with the arrow keys and Enter, or with
the mouse. The field shows the pick as a name; Backspace removes it whole. The
comment shows the name, and under it **Waiting on** and the name.

- The person, or each member of the team, gets **A comment asks you or your
  team** in their [Inbox](/docs/notifications), under **Needs your action**. It opens
  the task on the comment, reaches them from a muted project too, and replaces
  the new-comment notice for them.
- The question stays open until the person, or anyone on the team, replies in
  the comment's thread after it: **Reply** under the comment, or under any reply
  in its thread. It then reads **answered** and leaves their **Needs your
  action** tab. A new comment of theirs, or a reply in another thread, leaves it
  open, so an answer closes only the questions it answers.
- Answered somewhere else, on a call or in Slack? The person asked, a member of
  the team asked, or the comment's author can click **Mark answered**. A viewer
  changes nothing, this included.
- Only people who can open the project and the project's own teams can be
  mentioned, and not yourself. Editing a comment tells anyone newly mentioned
  and withdraws the question from anyone taken out; deleting it withdraws them
  all.
- An agent can ask someone too. An agent's comment answers nothing, even one
  written in your run; an agent that learns the answer elsewhere marks it
  answered with `board_answer_mention`, and is named as the one who answered.

The comment's text holds a mention as `@[Ana Ruiz](user:12)` or
`@[Design](team:3)`; that is how an agent writes one, with ids from
`board_list_members` (or `list_project_members` and `list_project_teams`
over [MCP](/docs/mcp)).

**Open questions for a report.** `board_list_mentions` in a workflow step, and
`list_mentions` over MCP, list a board's questions, oldest first: who each one
waits on (`waiting_on`), the task, who asked and when, the text and the
comment's link. They list the open ones unless `state` is `answered` or `all`,
and filter by `user_id` (with the teams that person is on), `team_id` or
`task_number`; archived tasks are left out. A status-report step can group them
by `waiting_on`. `board_get_comments` and `list_board_comments` give each
comment's `mentions`, each with whether it is answered. Each question's `id`
is what `board_answer_mention` (workflow step) and `answer_mention` (MCP, on the
**Mark answered** button's terms) take to mark it answered.

### Finding a card by id

Press `/` to open search and type the id (`42` or `#42`). The exact match
surfaces first, above any title matches. Title search continues to work as
before — a query like `login` still finds cards by name.

## Task budgets

A task budget caps what a task's runs may spend: time, cost, tokens and the
number of runs. When a limit is used up, no new run it covers starts. A run that
has already started runs to the end, and nothing restarts by itself after you
raise a limit: start the run again (**Run** on the task, or move the card).
Task budgets are behind the `task_budgets` flag, which the platform turns on per
company. With the flag off there is no budget UI and no limit stops a run.

- **Project default.** **Project settings → Default task budget** caps every
  task of the project over all its runs. A task inherits it, so a change applies
  at once to every task that does not override it.
- **Column budget.** In **Board Settings**, a column with a workflow has an
  **Edit budget** button. A budget belongs to the workflow, not to the column:
  it caps that workflow's runs on a task, wherever they were started. Two columns
  bound to the same workflow share one budget and one spend, and the field says so.
- **On a task.** The **Budget** section sits at the top of the task's **Runs**
  tab. It shows one row per limit in effect: its name ("Total time", "QA runs"), a
  slim progress bar and the spend against the limit ("25 min / 30 min"). A used-up
  limit is red. A measure with no limit, or with **No limit for this task**, is not
  listed. Without any limit, the section is a header with one **Set limits** button.
  Anyone who can edit the task presses that button (**Edit limits** once there are
  limits) to open the panel, which is closed by default. For each measure it has a
  number field and a **No limit for this task** checkbox. A blank field takes the
  default, and the default shows as the placeholder. The panel can also add a limit
  for another workflow. **Save limits** writes the changes.
- **Hints.** A **(?)** icon beside a budget heading explains it on hover.
- **On the card.** A bar shows the share used of the limit nearest its cap. Hover
  for every limit as absolute values, such as "QA time: 25m / 30m". A used-up
  limit is named on the card.
- **When a run is refused.** The launch is refused with "Task budget used up:" and
  the limit. A column trigger posts it as a system comment on the card.

Things to know:

- The whole history of the task counts, so a default added later can stop old
  tasks at their next run.
- The cap is soft. Runs that start together, and what a running run spends after
  the check, can overshoot a limit.
- The card counts finished runs and updates when a session or a run ends. The launch check also
  counts runs still going, with the time and usage they have so far, so the next
  column's run is refused while the previous run is still ending.
- Time runs from the run's start to its end and counts a pause waiting for a person.
  Time waiting for a worker does not count.
- Runtimes that report credits instead of tokens (`kiro_cli`, `copilot_cli`) add 0
  to a tokens limit.
- Tasks that ran before the release show their spend from their next finished run.

## Common gotchas

- **A card "stuck" in a bound column** usually means there's a
  `Gate` on it (e.g. a CI check that never completed, or a page review
  waiting for a verdict). A gate is not a trigger — it holds the
  auto-trigger until it resolves. Open the card and remove the gate: the
  task then goes on as its other gates decide, or its column's workflow
  runs again ([Where the task goes next](/docs/triggers-and-gates#where-the-task-goes-next)).
- **Auto-trigger didn't fire** — check the `cooldown_seconds` window
  and whether the binding was set to `manual` instead of `auto`.
- **Two workflows on one column** is not supported. Build a single
  workflow with branching steps instead.
