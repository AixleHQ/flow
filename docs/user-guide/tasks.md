# Tasks & the Board

**Boards** in the sidebar opens the project's board. This is where work enters
Flow and where results come back, so most people spend their day here.
**Tasks**, beside it, lists every task of the project in one table: see
[The Tasks list](#the-tasks-list).

## Columns

A board is ordered columns. Each column has a **purpose** — a sentence saying
what happens to a card while it sits there. That sentence is not decoration:
when a workflow runs from this column, the agent receives it as context.

A new project's board is empty and offers three templates:

| Template | Columns |
| --- | --- |
| **Simple Kanban** | Backlog · In Progress · Done |
| **Dev Team** | Backlog · Tech Design · Implementation · Code Review · QA · Ready for Release · Done |
| **Full SDLC** | The long form — design, tech design, development, QA, UAT, release, each with its own waiting column |

Pick one with **Use this template**, then add, rename, reorder, or remove
columns as the team's process changes. Columns collapse individually from the
header toggle or the column's ⋯ menu, and all at once with **Collapse all** —
a collapsed column still shows its cards as chips, coloured by their latest run.

## Cards

Create a card from a column's **+** button, or press **n** anywhere on the
board. A card carries a title, a description, a type, an assignee, tags, an
optional parent epic, subtasks, comments, attachments, and the board's own
[task fields](#task-fields).

The assignee is a person or a [team](../design/project-teams.md).
A card assigned to a team shows the team's name, and each of its runs goes to
one member, picked when the run starts — so two runs of the same card can land
with different people. Select several cards to assign them all at once, to a
person or a team, from the selection bar.

The **⋯** menu on a card moves it without dragging: **Move to top** and
**Move to bottom** of its column, or **Move to column** and the column's name.

Open a card and the detail drawer has tabs:

- **Details** — description, assignee, tags, the column it sits in (moving it
  from the **Column** select is the same as dragging it), and a *Latest run*
  tile. The fields are read-only, so text can be selected and copied: **Edit**
  opens them, **Save** applies every change at once and **Cancel** drops them.
  The column stays a live control.
- **Runs** — shown once the card has runs, or sits in a column that starts a
  workflow. Every workflow run this card has triggered, newest first, with
  who it ran as — *Planner → Anna* when a team handed it to Anna. Click one to
  jump into the session.
- **Comments** — the conversation. Agents comment here too, so you can filter
  by author type to read only what people wrote, or only what agents produced.
- **Assets** — files attached to the card. Drop several files on the drop zone,
  or click it and select several files, to attach them all at once.
- **Activity** — what people and agents did on this card, newest first. An
  edit names the fields it changed; **Show changes** opens their old and new
  values.
- **Analytics** — what this single card has cost: run time, tokens, spend.

**Open as page** (↗ in the drawer header) opens the card as a page of its own,
and **Copy link** copies its address to share.

**Activity** (top of the board) opens a slide-over with everything that has
happened on the board recently — it stays open while you keep working.

### Task fields

A board can keep data of its own on every card — a start date, an hours
estimate, the stage a piece of work is in — instead of in tags or the
description. The **Task fields** card of the project's **Settings** is where
you add them: give each a label, a type — **Text**, **Number**,
**Date**, or **Choice** (one of a list you type in) — and, if you like, a
description that shows when you hover over its name.

The fields then sit under the card's properties, in the drawer and on the
card's page, and the **Create task** form asks for them. A text or a number is
saved when you leave it, a date or a choice when you pick it, and the card's
**Activity** names the field that changed.

- Workflows and the Flow MCP read and set the same fields by their key, and
  find cards by them — see [Board → Task fields](./board.md#task-fields).
- A field's type can change only while no card holds a value for it.
- Removing a field, or one of its choices, clears it from every card that had it.

## Finding things

- **Search** — press **/** to jump into it; it searches the whole board, not
  just loaded cards.
- **Type**, **Assignee**, **Tags** — filters that narrow the board; the
  assignee filter takes a person or a team. Clicking a tag on a card filters by
  it, clicking again clears it.
- **Archived** — hidden by default, revealed with the toggle. To bring several
  back, turn it on, press **Bulk**, select them and press **Unarchive**.
- **Presets** — saved views. Two are built in: **My Work** (only your cards)
  and **All Bugs**. Save your own filter combination as a preset and share it
  with the team, or keep it to yourself. Saved views belong to the project:
  the board and the [Tasks list](#the-tasks-list) offer the same ones.

## The Tasks list

**Tasks** in the sidebar lists every task of the project, whatever board its
column sits on, the most recently changed first. A row shows the task's
number, title, **Board › Column**, assignee (a person or a team), type,
priority, epic, and when it last changed. The place reads *Dev › Code review*;
a column on two boards reads *Dev, QA › Ready for QA*, and a column on no
board *Not on any board › Icebox*. The list updates as tasks change, and
**Load more** at the bottom brings the next page.

Click a row to open the task in the same drawer as on the board, over the
list. The address gets `?n=` and the task's number, so a copied link opens the
task.

The filters:

- **Search** — a title, or a number such as `#12`. Press **/** to jump into it.
- **Board** — one or several boards, and **Not on any board** for the columns
  no board holds.
- **Column**, **Type**, **Priority**, **Epic**, **Assignee** (a person or a
  team) and **Tags**.
- **Fields** — the [task fields](#task-fields): a text field matches what it
  contains, any other field its value.
- **Active**, **Archived** or **All** — archived tasks stay out until you ask
  for them.

**Presets** are the project's saved views, the same list as on the board.
**Save current filters** saves the filters as a view, for you or shared with
the team, and the board offers it too. On a board, a view applies every filter
except **Board**.

Viewers can read, filter and open every task; saving a view or changing a task
needs a role that can change the project.

## Starting work from the board

Binding a column to a workflow is what turns a board into an assembly line.
Board settings (the toolbar's settings button) is where a
column gets its workflow and whether it fires **automatically** on entry or
waits for a person to press **Run workflow** on the card.

Once bound:

- Dropping a card into the column starts the run (auto), or offers the button
  (manual).
- A failed run offers **Retry run** from the card.
- The card's chips show the state of its latest runs and of any CI gate it is
  waiting on — see [Triggers & gates](./triggers-and-gates.md).

> tip A column with no binding is still useful. Plenty of teams automate two
> columns out of seven and leave the rest as an ordinary Kanban board.
