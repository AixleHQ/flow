# Board

A project's work sits in columns, and every card is a unit of work — and where
automation lives. A **board** shows an ordered selection of the project's
columns. A project starts with one board and can have several: one per team or
per part of the process, over the same tasks, people and workflows.

## Anatomy

| Concept             | What it is                                                       |
| ------------------- | ---------------------------------------------------------------- |
| **Column**          | A named, ordered stage (e.g. *In Progress*, *Code Review*).       |
| **Board**           | An ordered selection of the project's columns, with a name and a key (`DEV`). |
| **Task**            | A card with title, description (markdown), type, priority, tags, and the project's task fields. |
| **Subtask**         | One level of nesting (epic → story).                              |
| **Comment**         | Threaded discussion; agents can tag comments (`code_review`, `qa_report`). |
| **Asset**           | File attached to a task; the agent fetches it with `board_get_task_assets` (not mounted in the container). |
| **Gate**            | External blocker — e.g. waiting for a GitHub PR check.            |
| **Activity log**    | Immutable event stream — every move, comment, run.                |

## Several boards

Columns and tasks belong to the project; a board only shows some of its
columns, in its own order. A column can sit on several boards — its tasks show
on each, and a card moved on one board moves on all of them — or on none, and
then its tasks are still in the project's **Tasks** list.

- **Switching.** With two or more boards, the board's title is a menu of the
  boards, with each board's key and task count. Each board has its own address,
  `…/board/<KEY>`; `…/board` opens the board you opened last. A project with
  one board keeps `…/board`, and its page is titled **Boards**.
- **New board** (the button at the top of the board page, the title menu, or
  the Column map) takes a name, a key
  of 2–5 capital letters or digits (made from the name until you edit it; `MAP`
  is reserved) and its columns: columns the project already has, new ones, or both. Board names and
  keys are unique in the project, and so are column names: a column the
  project already has is added, not created twice. The boards you already have
  keep their names; rename one in its **Board settings**.
- **Board settings** (the gear) change a board's name, key and columns. A column
  other boards also show is marked **Also on …**. **Remove from board** takes a
  column off this board only; its tasks stay in the project. Deleting a column
  takes it off every board, and is refused while it holds tasks.
- **Delete board** removes the grouping only. Its columns, their tasks and
  workflows stay in the project; a column no other board shows is then on no
  board. The last board cannot be deleted. An old link to a deleted board opens
  another board and says who deleted it.
- **Column map** (the map icon in the toolbar) shows every column of the
  project once, the boards that show it, and how tasks moved between columns.
- A task's drawer shows the boards its column is on, and its **Journey** tab
  lists the columns it went through, who moved it and the workflow run that did.
- The **Column** select and **Move to** offer every column of the project,
  grouped by board. A task moved to another board's column leaves this board,
  and a message says where it went, with a link to that board.
- A search that finds nothing on the open board lists the matches on the other
  boards. Typing `#12` and pressing Enter opens task 12 wherever it is.

A column starts at most one workflow, on whichever board a card enters it.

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

The first time you open a new project's board, pick one of three column presets.
The board they make is named **Default**, with the key `DEF`; later boards start
from the project's columns instead:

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

- Task title, number, internal id, column, priority, tags, the board's own fields and assignee.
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

## Task fields

A project can define fields of its own, which every task of the project, on
whichever board, can then hold a value for, besides the built-in ones: a start date, an hours estimate,
the stage a piece of work is in. Define them in the **Task fields** card of the
project's **Settings**; members who may only view the project see the fields
there without a way to change them.

| Type     | Holds                                     | Example        |
| -------- | ----------------------------------------- | -------------- |
| `text`   | Text, up to 2,000 characters              | `Ana (Finance)` |
| `number` | A number, whole or with up to 6 decimals  | `12`, `4.5`    |
| `date`   | A date, written `YYYY-MM-DD`              | `2026-12-31`   |
| `enum`   | One of the choices the field lists        | `pilot`        |

Each field has a label people see and a **key** agents and tools name it by
(`start_date`). The key is made from the label when the field is added and
never changes afterwards, so a step's instructions that name it keep working
when the label is renamed. A project holds up to 50 fields.

The values show under the task's properties, in the drawer and on the task's
page, and the Create task drawer asks for them. A text or number is saved when
you leave its input; a date or a choice when you pick it. A change to a value is
in the task's activity, under the field's label, when it is made on the board.

- A value that does not fit its field (a date that is not a date, a choice the
  field does not list) is refused with the reason, and nothing of that save is
  kept.
- A field's type changes only while no task holds a value for it.
- Removing a field, or a choice of an enum, clears it from every task that held
  it.
- A template exported from the project leaves the fields out, and its notes say
  so: add them in the project the template is installed in.

**Agents.** A step's context lists the task's values by label and key, and names
the fields it has no value for. `board_get_board_info` returns the fields with
their types and choices, `board_get_task` and `board_list_tasks` return each
task's `fields`, and `board_create_task` and `board_update_task` take `fields`
to set them: keys left out keep their value, `null` or `""` clears one.
`board_list_tasks` also finds tasks by them:

```json
{ "fields": { "start_date": { "lte": "2026-12-31" }, "stage": ["pilot", "live"], "hours": { "gt": 4 } } }
```

A bare value matches exactly and a list matches any of its values. An object
combines operators, all of which must hold: `eq`; `gt`, `gte`, `lt`, `lte` on
numbers and dates; `in`; `contains` on text; `empty` (`true` or `false`). A key
the board does not define, an operator not in this list, or a value its field
could not hold is refused with the reason.

Over the personal MCP server the same reads and writes are on
`get_board_task`, `list_board_tasks`, `create_board_task` and
`update_board_task`, and `list_board_fields`, `create_board_field`,
`update_board_field` and `delete_board_field` define the fields themselves.

## Task IDs

Every task has a number, unique in its project and the same on every board,
that is stable for its lifetime. It appears next to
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
- **Column budget.** In **Board settings**, a column with a workflow has an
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
