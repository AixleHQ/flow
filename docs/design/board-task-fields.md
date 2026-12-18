# Board task fields

Built.

A project defines task fields — text, number, date, or one of a list of
choices — and every task of the project, on whichever board, can hold a value
for each. (Fields were per board until projects could have several boards;
they moved to the project with the columns and tasks.) Workflow
steps, the personal MCP server, the REST API and the board UI read and write
them by key, and the two list tools find tasks by them. The user-facing rules
are in [Board → Task fields](../user-guide/board.md#task-fields); this page
records how it is built and why.

## Why

Teams kept structured data in tags (`start:2026-12-01`, `stage:pilot`) and in
descriptions, and every step that needed it parsed free text. A field gives
each value one place, one type and one name a step can rely on.

## Data

| Table | Column | Notes |
| --- | --- | --- |
| `board_fields` | `project_id` | Cascade on project delete. |
| | `key` | `^[a-z][a-z0-9_]{0,39}$`, unique per project, made from the label, never changed after create. A model validation and a database check constraint both hold it. |
| | `label`, `description`, `position` | What people see, and the order. |
| | `field_type` | `text`, `number`, `date`, `enum` (check constraint). |
| | `options` | jsonb array; the choices of an `enum`, empty otherwise. |
| `board_tasks` | `field_values` | jsonb object, `{}` by default, keyed by field key (check constraint: an object). |

Values are stored as JSON: text and enum choices and dates as strings (dates
as ISO `YYYY-MM-DD`), numbers as JSON numbers. A task holds no entry for a field
it has no value for; clearing a value removes the key.

There is no GIN index on `field_values`. Every query is scoped to one project
first, which is small; an index waits for a project where that stops being true.

## Writing a value

`BoardTask#assign_fields(changes)` merges: keys the call names are set, keys it
leaves out keep their value, and `nil` or `""` clears one. Each value goes
through `BoardField#cast` for its field, which returns the canonical value or
raises; validation then reports a key the project does not define, or a value
its field refuses, and nothing of that save is kept. `TaskService.update` and
the agent's `board_update_task` lock the task row for the merge, so two writers
changing different fields of one task both land.

| Type | Accepts | Stored |
| --- | --- | --- |
| `text` | a string or number, up to 2,000 characters | string |
| `number` | a number, or a string of digits with up to 6 decimals, under 10^15 in size | number |
| `date` | `YYYY-MM-DD` that is a real date | string |
| `enum` | one of the field's options | string |

Schema changes and their effect on values:

- The key never changes, so instructions that name it keep working when the
  label is renamed.
- The type changes only while no task holds a value.
- Removing an option of an enum, or the field, clears that value from every
  task of the project in one `UPDATE … SET field_values = field_values - key`.
- A project holds up to 50 fields, and an enum up to 50 options.

Activity: a change to `field_values` is recorded per field, as `field:<key>`,
and the feed names it by the field's label.

## Filtering

`BoardFields::Filter.apply(scope, project:, conditions:)` turns a hash of
`key => condition` into SQL. A bare value means `eq`, an array means `in`, and
an object combines operators, all of which must hold:

| Operator | Types | SQL |
| --- | --- | --- |
| `eq`, `in` | all | `field_values ->> key = value` (numbers compared as numbers) |
| `gt`, `gte`, `lt`, `lte` | number, date | numbers as `numeric`; dates as ISO text, which sorts as the date does |
| `contains` | text | `ILIKE '%value%'`, with the value's `%` and `_` escaped |
| `empty` | all | `field_values -> key IS NULL` / `IS NOT NULL` |

### No SQL injection

Nothing a caller sends reaches the SQL text:

1. **Keys.** A key must be a field of the project, looked up in `board_fields`;
   any other key is refused before SQL is built. Keys are also bound as
   parameters, and the format check (application and database) means even a
   stored key could not hold a quote.
2. **Operators.** Each operator maps to a frozen SQL fragment in
   `BoardFields::Filter`; an operator not in the table is refused. The caller's
   operator name is never interpolated.
3. **Values.** Every value is cast by its field first (a value it cannot hold is
   refused), then bound as a parameter. `contains` escapes LIKE wildcards.
4. **Numbers.** The numeric comparison casts only when
   `jsonb_typeof(value) = 'number'`, so a text value stored under a number key
   cannot make the cast fail and turn a filter into an error.
5. **Ransack** (the board's search) never exposes `field_values`.

`test/services/board_fields/filter_test.rb` and `test/models/board_field_test.rb`
send SQL-shaped keys, operators and values and check they are refused or
matched as literal text.

## Surfaces

- **Agent tools.** `board_get_board_info` lists the fields;
  `board_get_task` and `board_list_tasks` return `fields`; `board_create_task`
  and `board_update_task` take them; `board_list_tasks` filters by them. A step's
  context lists the task's values and names the fields it has none for.
- **Personal MCP.** The same on `get_board_task`, `list_board_tasks`,
  `create_board_task`, `update_board_task`, plus `list_board_fields`,
  `create_board_field`, `update_board_field`, `delete_board_field`.
- **REST API.** `/api/v1/projects/:project_id/fields` (index, create, update,
  destroy, `PATCH reorder`); a task's `fields` in the task API.
- **UI.** The **Task fields** card of the project's Settings defines them; the task drawer,
  the task page and the Create task drawer show and edit the values.

## Not built

- Templates: an export leaves the fields out and says so in its notes; installing
  a template creates none.
- Filtering, sorting or grouping the board by a field in the UI, and showing a
  field on the card.
- Triggers on a field's value (a date reached, a value changed).
- Required fields: every field is optional.
