# Multiple boards per project

**Status:** Built.

A project holds one or more boards. A board is an ordered selection of the
project's columns; it owns no column and no task. One process stays in one
project: the same people, workflows and secrets, shown to several teams as the
part of the flow each team works on.

---

## 1. Model

| Table | Belongs to | Notes |
|---|---|---|
| `boards` | project | `name` (unique in the project, case-insensitive), `key` (2–5 upper-case letters or digits, unique in the project, `MAP` reserved), `lock_version` |
| `board_columns` | project | `name` unique in the project by `lower(btrim(name))`; no position of its own |
| `board_column_placements` | project, board, column | `position` on that board; unique `(board_id, board_column_id)` and `(board_id, position)` |
| `board_tasks` | project, column | `number` unique in the project; `projects.last_task_number` is the counter |
| `board_fields`, `board_view_presets`, `board_activities` | project | the same for every board |
| `board_visits` | user, board | the board a person last opened, for `/board` without a key |
| `column_transitions` | task, columns | a deleted column's transitions stay with a null column |

A column sits on any number of boards, or on none: a column on no board still
holds its tasks and shows on the Column map and in the Tasks list. A task is on
every board that holds its column.

Composite foreign keys keep a placement's board and column, and a task's
column, in one project: `(board_id, project_id)` and `(board_column_id,
project_id)` reference unique `(id, project_id)` indexes. `TenantScope` scopes a
column id a caller sends to the project, so another project's column is "not
found".

There is no `Project#board`, `BoardTask#board` or `BoardColumn#board`. Code that
needs the tasks, columns or fields of a project reads them from the project.

## 2. Board addressing

`Boards::Resolver` is the one place that turns a caller's `board` argument (a
key, any letter case) into a board:

- `find(key)`: nil without a key, meaning the whole project.
- `require!(key)`: without a key, the project's only board; with two or more
  boards, `board required`.
- `check_column!(board, column)`: refuses a column the named board does not hold.

Only a call that changes one board's layout needs a board: create a column,
reorder columns, and the board's own update and delete. Every other call works
on the project: lists without a board cover every column in the column order
below, and a task is addressed by its number alone. A project with one board
therefore accepts every call it accepted before boards could be several.

The refusals and their texts are `Boards::Error` subclasses in
`app/services/boards.rb`. Personal MCP tools and in-session tools return the
message unchanged; REST returns `{ code, message }` with 422, or 409 for a board
changed since it was loaded.

An agent creating a task in a session always names the column (`column_name`
is required in every project). Left out, the tool answers with every board and
its columns, the block the step's instructions carry:

```
### Boards
- Dev (DEV): Ready for dev, In progress, Code review, Ready for QA
- QA (QA): Ready for QA, Testing, Done
- Not on any board: Icebox
Column names are unique in this project. Name a column when you create a task.
```

## 3. Column order

Where a list covers the whole project, columns come in one line: boards in
creation order, each board's columns in its order, each column once at its
first place, then the columns no board holds by id
(`BoardColumn.in_project_order`). The first board is the first created.

## 4. Columns

`Boards::Columns` creates a column on a board, renames it and deletes it. A
column that holds any task, an archived one included, is not deleted: the
caller is told how many tasks to move first. Deleting a column takes it off
every board that holds it.

A board made from a column preset keeps `preset_origin` until any of its
columns changes.

### Composing boards

`Boards::Compose` creates a board and changes its name, key and columns, for
the page, REST, the personal MCP tools and templates alike. A board starts from
existing columns (`column_ids`, any of the project's), new ones
(`new_columns`), or both; it needs at least one. Saving the columns replaces
the board's placements with the list as sent, in that order. An update carries
the `lock_version` the caller loaded and is refused as `board_conflict` when
the board changed since. Every change records `board_created` or
`board_updated` in the project's activity.

`Boards::Destroy` deletes a board under a project row lock, so two requests
cannot delete a project's last two boards at once; the last board is refused.
It deletes the placements only: the columns, their tasks and workflows stay,
and a column the board alone held is then on no board. The `board_deleted`
event keeps the name and key, so an old link to the board's key can say who
deleted it.

## 5. Realtime

`BoardRefresh` collects refresh requests during a request or job and sends each
once at the end:

- `request_columns`: every board that holds the column, and the project tasks
  stream;
- `request_board`: that board, and the project tasks stream;
- `request_project`: every board of the project, and the project tasks stream.

The project tasks stream (`[project, :tasks]`) feeds the Column map and the
Tasks list. A refresh never bumps a board's `lock_version`: it moves only when
the board's settings are saved, so a task move does not make an open Board
settings dialog fail.

## 6. Pages

- **Board** (`/board`, `/board/:key`): one board. A project with one board
  keeps `/board`; with more, `/board` opens the board the person opened last
  (`board_visits`), else the first. An unknown key opens the last board with a
  notice, which names who deleted the board when its key belongs to a deleted
  one. `?n=` with a task the board does not show opens the task on a board that
  does.
- **Column map** (`/board/map`): every column once, in column order, with the
  boards that hold it, and the moves between columns over the last 7, 14 or 30
  days (`Boards::Moves`): observed moves grouped by from, to, who moved
  (a workflow run, a person, or automation) and workflow, each with its count
  and latest tasks; and the moves pending gates would make.
- **Tasks** (`/tasks`): every task of the project in one list, filtered by the
  saved-view filters (`Boards::TaskFilter`: board, no board, column, assignee,
  team, epic, type, priority, search, task fields, archived) and sorted by last
  change. Saved views belong to the project, so one view works on the board
  and in the list.
- **Journey** (task drawer and page): the columns the task went through,
  newest first, from `board_transitions`, each with who moved it and the
  workflow run that did, and the column it was created in (`Boards::Journey`).

## 7. Release migration and rollback

Eight migrations, from `20261218111755` to `20261218111818`:

1. `projects.last_task_number`, filled from the board's counter.
2. Duplicate column names in a project get " 2", " 3" appended to the later
   ones; the migration logs the count only.
3. `board_columns.project_id` and `board_column_placements`, one placement per
   column at its old position.
4. `boards.key` and `lock_version`; every board becomes "Default" with the key
   `DEF`.
5. `project_id` on tasks, fields, saved views and activity.
6. A deleted column's transitions stay.
7. `board_visits`.
8. Constraints and composite keys; the old `board_id` columns and the board's
   counter go.

Every task keeps its number and column.

The down migrations glue each project's boards into its first board: columns
ordered by board, then position; a shared column once, at its first board's
position; columns on no board last. They drop the board events and the saved
view filters the one-board release does not know, and the transitions into
deleted columns. To roll back, run the down migrations with the new image,
newest first, then deploy the previous images.

## 8. Telemetry

- Sentry issues raised by board resolution carry the tag `area: boards`.
- A `board_required` or `column_required` refusal is logged with the project,
  the tool and the caller; the same caller's next call of that tool within five
  minutes is logged as `<code>_retry` with its outcome. Both tool executors (the
  personal MCP server and a session's in-process tools) wrap every call in
  `Boards::Telemetry.track` for this.
- `board_created` goes to product analytics with the source: `ui`, `mcp` or
  `template`.
