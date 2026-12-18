# Checking the multi-board migration on a production copy

The release that lets a project hold several boards moves every board's
columns, tasks, task fields, saved views and activity to the project
([design/multi-boards.md](../design/multi-boards.md)). Before it ships, run its
migrations up, down and up again on a copy of the production database, and
confirm every task keeps its number and its column each time. Never run these
steps against production itself.

The release's migrations, oldest first:

```
20261218111755  20261218111758  20261218111802  20261218111805
20261218111808  20261218111812  20261218111815  20261218111818
```

## 1. Make the copy

1. Restore the latest production snapshot into a new database instance that
   nothing else connects to.
2. Run the release image (the `web` image of the release candidate) with
   `DATABASE_URL` pointing at the copy. No worker, no Temporal, no traffic: only
   a shell (`bin/rails dbconsole` and `bin/rails db:migrate…`).
3. Confirm the copy is on the schema before the release:

   ```sql
   SELECT max(version) FROM schema_migrations WHERE version < '20261218111755';
   SELECT count(*) FROM schema_migrations WHERE version >= '20261218111755'; -- 0
   ```

## 2. Record the state before

In `bin/rails dbconsole`:

```sql
CREATE TABLE mb_check_tasks AS
  SELECT t.id, b.project_id, t.number, t.board_column_id
  FROM board_tasks t JOIN boards b ON b.id = t.board_id;

CREATE TABLE mb_check_counters AS
  SELECT project_id, last_task_number FROM boards;

CREATE TABLE mb_check_counts AS
  SELECT 'boards' AS t, count(*) AS n FROM boards
  UNION ALL SELECT 'board_columns', count(*) FROM board_columns
  UNION ALL SELECT 'board_tasks', count(*) FROM board_tasks
  UNION ALL SELECT 'board_fields', count(*) FROM board_fields
  UNION ALL SELECT 'board_view_presets', count(*) FROM board_view_presets
  UNION ALL SELECT 'board_activities', count(*) FROM board_activities
  UNION ALL SELECT 'column_transitions', count(*) FROM column_transitions;
```

Rails does not know these tables; they stay out of the schema dump because the
copy is thrown away.

## 3. Up, and time it

```sh
time bin/rails db:migrate
```

Write down the wall time of the whole run and of each migration (the log
prints each). The longest one bounds how long the old pods fail board queries
during the rolling deploy.

The log prints counts only, for example how many column names it renamed.

## 4. Check after up

Each query must return 0.

```sql
-- every task keeps its project, number and column
SELECT count(*) FROM mb_check_tasks c LEFT JOIN board_tasks t ON t.id = c.id
WHERE t.id IS NULL OR t.project_id <> c.project_id
   OR t.number <> c.number OR t.board_column_id <> c.board_column_id;

-- no project's counter went down
SELECT count(*) FROM mb_check_counters c JOIN projects p ON p.id = c.project_id
WHERE p.last_task_number < c.last_task_number;

-- every column is on its board, and every board is Default (DEF)
SELECT count(*) FROM board_columns c
LEFT JOIN board_column_placements p ON p.board_column_id = c.id WHERE p.id IS NULL;
SELECT count(*) FROM boards WHERE name <> 'Default' OR key <> 'DEF';

-- column names are unique per project
SELECT count(*) FROM (
  SELECT project_id, lower(btrim(name)) FROM board_columns GROUP BY 1, 2 HAVING count(*) > 1
) d;
```

Compare the row counts with `mb_check_counts`: every table keeps its rows, and
`board_column_placements` has one row per column.

## 5. Down

Newest first, with the release image:

```sh
for v in 20261218111818 20261218111815 20261218111812 20261218111808 \
         20261218111805 20261218111802 20261218111758 20261218111755; do
  bin/rails db:migrate:down VERSION=$v || break
done
```

Then check, each query returning 0:

```sql
SELECT count(*) FROM mb_check_tasks c
LEFT JOIN board_tasks t ON t.id = c.id
LEFT JOIN boards b ON b.id = t.board_id
WHERE t.id IS NULL OR b.project_id <> c.project_id
   OR t.number <> c.number OR t.board_column_id <> c.board_column_id;

SELECT count(*) FROM mb_check_counters c JOIN boards b ON b.project_id = c.project_id
WHERE b.last_task_number < c.last_task_number;

SELECT count(*) FROM (SELECT project_id FROM boards GROUP BY 1 HAVING count(*) > 1) d;
```

After a down, boards keep the name "Default" and renamed duplicate column names
keep their suffix; both are expected.

## 6. Up again

Run step 3 and the checks of step 4 again. The second up must give the same
result as the first.

## 7. Report and clean up

Record in the release ticket: the date of the snapshot, the wall time of each
up and of the down, and that every check returned 0. Then drop the copy.
