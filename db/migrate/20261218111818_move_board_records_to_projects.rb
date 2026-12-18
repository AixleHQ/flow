# frozen_string_literal: true

require_relative "20261218111758_rename_duplicate_board_column_names"

# The last step of the multi-board release (docs/design/multi-boards.md). Pods
# still on the previous image may have written rows during the earlier steps,
# so this one reconciles before it constrains: counters, project ids,
# placements, keys and column names. Then it adds the project-level constraints
# and drops what tied a record to its board.
#
# Rolled back, it glues each project's boards into its first board, so the
# previous code finds one board per project with every task in its column and
# number.
class MoveBoardRecordsToProjects < ActiveRecord::Migration[8.1]
  RECORD_TABLES = %i[board_tasks board_fields board_view_presets board_activities].freeze
  NEW_EVENT_TYPES = %w[board_created board_updated board_deleted].freeze
  NEW_FILTER_KEYS = %w[epic_id board_ids no_board column_ids fields archived].freeze

  def up
    reconcile
    constrain
    drop_board_ties
  end

  def down
    restore_board_ties
    glue_boards
    restore_board_constraints
    remove_project_constraints
  end

  private

  def reconcile
    execute(<<~SQL.squish)
      UPDATE projects SET last_task_number = GREATEST(
        projects.last_task_number,
        COALESCE((SELECT MAX(boards.last_task_number) FROM boards WHERE boards.project_id = projects.id), 0),
        COALESCE((SELECT MAX(board_tasks.number) FROM board_tasks JOIN boards ON boards.id = board_tasks.board_id
                  WHERE boards.project_id = projects.id), 0)
      )
    SQL

    (%i[board_columns] + RECORD_TABLES).each do |table|
      filled = exec_update(<<~SQL.squish)
        UPDATE #{table} SET project_id = boards.project_id
        FROM boards WHERE boards.id = #{table}.board_id AND #{table}.project_id IS NULL
      SQL
      say "filled the project of #{filled} #{table} rows written during the release" if filled.positive?
    end

    placed = exec_update(<<~SQL.squish)
      INSERT INTO board_column_placements (project_id, board_id, board_column_id, position, created_at, updated_at)
      SELECT board_columns.project_id, board_columns.board_id, board_columns.id,
             COALESCE((SELECT MAX(p.position) FROM board_column_placements p WHERE p.board_id = board_columns.board_id), 0)
               + ROW_NUMBER() OVER (PARTITION BY board_columns.board_id ORDER BY board_columns.position, board_columns.id),
             NOW(), NOW()
      FROM board_columns
      WHERE NOT EXISTS (SELECT 1 FROM board_column_placements p WHERE p.board_column_id = board_columns.id)
    SQL
    say "placed #{placed} columns created during the release" if placed.positive?

    keyed = exec_update("UPDATE boards SET name = 'Default', key = 'DEF' WHERE key IS NULL")
    say "named #{keyed} boards created during the release Default" if keyed.positive?

    renamed = RenameDuplicateBoardColumnNames.new.rename_duplicates
    say "renamed #{renamed} column names duplicated during the release" if renamed.positive?
  end

  def constrain
    (%i[board_columns] + RECORD_TABLES).each { |table| change_column_null table, :project_id, false }
    change_column_null :boards, :key, false

    add_index :boards, %i[id project_id], unique: true
    add_index :boards, %i[project_id key], unique: true
    add_index :boards, "project_id, lower((name)::text)", unique: true, name: "index_boards_on_project_id_and_lower_name"
    add_check_constraint :boards, "key ~ '^[A-Z0-9]{2,5}$' AND key <> 'MAP'", name: "boards_key_format"

    add_index :board_columns, %i[id project_id], unique: true
    add_index :board_columns, "project_id, lower(btrim((name)::text))", unique: true,
                                                                         name: "index_board_columns_on_project_id_and_name"

    remove_foreign_key :board_column_placements, column: :board_id
    remove_foreign_key :board_column_placements, column: :board_column_id
    add_foreign_key :board_column_placements, :boards, column: %i[board_id project_id], primary_key: %i[id project_id],
                                                       on_delete: :cascade, name: "fk_board_column_placements_board"
    add_foreign_key :board_column_placements, :board_columns, column: %i[board_column_id project_id],
                                                              primary_key: %i[id project_id], on_delete: :cascade,
                                                              name: "fk_board_column_placements_column"

    remove_foreign_key :board_tasks, :board_columns
    add_foreign_key :board_tasks, :board_columns, column: %i[board_column_id project_id], primary_key: %i[id project_id],
                                                  name: "fk_board_tasks_column"
    add_index :board_tasks, %i[project_id number], unique: true
    add_index :board_tasks, %i[project_id archived_at]

    add_index :board_fields, %i[project_id key], unique: true
    add_index :board_view_presets, %i[project_id user_id name], unique: true
    add_index :board_view_presets, %i[project_id shared]
    add_index :board_activities, %i[project_id created_at]
  end

  def drop_board_ties
    (%i[board_columns] + RECORD_TABLES).each { |table| remove_reference table, :board, foreign_key: true }
    remove_column :board_columns, :position
    remove_column :boards, :last_task_number
    remove_index :boards, :project_id
  end

  def restore_board_ties
    add_column :boards, :last_task_number, :integer, null: false, default: 0
    add_column :board_columns, :position, :integer
    (%i[board_columns] + RECORD_TABLES).each { |table| add_reference table, :board, index: false }
  end

  def glue_boards
    created = exec_update(<<~SQL.squish)
      INSERT INTO boards (project_id, name, key, created_at, updated_at)
      SELECT owners.project_id, 'Default', 'DEF', NOW(), NOW()
      FROM (#{(%i[board_columns] + RECORD_TABLES).map { |t| "SELECT project_id FROM #{t}" }.join(' UNION ')}) owners
      WHERE NOT EXISTS (SELECT 1 FROM boards WHERE boards.project_id = owners.project_id)
    SQL
    say "created a board for #{created} projects that had none" if created.positive?

    execute(<<~SQL.squish)
      CREATE TEMPORARY TABLE kept_boards AS
      SELECT DISTINCT ON (project_id) project_id, id FROM boards ORDER BY project_id, created_at, id
    SQL

    execute(<<~SQL.squish)
      WITH board_ranks AS (
        SELECT id, ROW_NUMBER() OVER (PARTITION BY project_id ORDER BY created_at, id) AS board_rank FROM boards
      ), first_places AS (
        SELECT DISTINCT ON (p.board_column_id) p.board_column_id, board_ranks.board_rank, p.position
        FROM board_column_placements p JOIN board_ranks ON board_ranks.id = p.board_id
        ORDER BY p.board_column_id, board_ranks.board_rank, p.position
      ), ordered AS (
        SELECT board_columns.id, ROW_NUMBER() OVER (
          PARTITION BY board_columns.project_id
          ORDER BY first_places.board_rank NULLS LAST, first_places.position NULLS LAST, board_columns.id
        ) AS position
        FROM board_columns LEFT JOIN first_places ON first_places.board_column_id = board_columns.id
      )
      UPDATE board_columns SET position = ordered.position, board_id = kept_boards.id
      FROM ordered, kept_boards
      WHERE ordered.id = board_columns.id AND kept_boards.project_id = board_columns.project_id
    SQL

    RECORD_TABLES.each do |table|
      execute(<<~SQL.squish)
        UPDATE #{table} SET board_id = kept_boards.id FROM kept_boards WHERE kept_boards.project_id = #{table}.project_id
      SQL
    end

    execute(<<~SQL.squish)
      UPDATE boards SET last_task_number = projects.last_task_number
      FROM kept_boards, projects
      WHERE kept_boards.id = boards.id AND projects.id = boards.project_id
    SQL

    removed = exec_delete("DELETE FROM boards WHERE id NOT IN (SELECT id FROM kept_boards)")
    say "glued #{removed} boards into the first board of their project"

    events = exec_delete(<<~SQL.squish)
      DELETE FROM board_activities WHERE event_type IN (#{NEW_EVENT_TYPES.map { |t| connection.quote(t) }.join(', ')})
    SQL
    say "deleted #{events} board activities the previous version does not know"

    stripped = exec_update(<<~SQL.squish)
      UPDATE board_view_presets SET filters = filters - ARRAY[#{NEW_FILTER_KEYS.map { |k| connection.quote(k) }.join(', ')}]::text[]
      WHERE jsonb_exists_any(filters, ARRAY[#{NEW_FILTER_KEYS.map { |k| connection.quote(k) }.join(', ')}]::text[])
    SQL
    say "stripped new filters from #{stripped} saved views"
    execute("DROP TABLE kept_boards")
  end

  def restore_board_constraints
    change_column_null :board_columns, :position, false
    (%i[board_columns] + RECORD_TABLES).each do |table|
      change_column_null table, :board_id, false
      add_foreign_key table, :boards, on_delete: :cascade
      add_index table, :board_id
    end

    add_index :boards, :project_id, unique: true
    add_index :board_columns, %i[board_id position], unique: true
    add_foreign_key :board_tasks, :board_columns
    add_index :board_tasks, %i[board_id archived_at]
    add_index :board_tasks, %i[board_id number], unique: true
    add_index :board_fields, %i[board_id key], unique: true
    add_index :board_view_presets, %i[board_id shared]
    add_index :board_view_presets, %i[board_id user_id name], unique: true
    add_index :board_activities, %i[board_id created_at]
  end

  def remove_project_constraints
    remove_index :board_activities, %i[project_id created_at]
    remove_index :board_view_presets, %i[project_id shared]
    remove_index :board_view_presets, %i[project_id user_id name]
    remove_index :board_fields, %i[project_id key]
    remove_index :board_tasks, %i[project_id archived_at]
    remove_index :board_tasks, %i[project_id number]
    remove_foreign_key :board_tasks, name: "fk_board_tasks_column"

    remove_foreign_key :board_column_placements, name: "fk_board_column_placements_column"
    remove_foreign_key :board_column_placements, name: "fk_board_column_placements_board"
    add_foreign_key :board_column_placements, :board_columns, on_delete: :cascade
    add_foreign_key :board_column_placements, :boards, on_delete: :cascade

    remove_index :board_columns, name: "index_board_columns_on_project_id_and_name"
    remove_index :board_columns, %i[id project_id]
    remove_check_constraint :boards, name: "boards_key_format"
    remove_index :boards, name: "index_boards_on_project_id_and_lower_name"
    remove_index :boards, %i[project_id key]
    remove_index :boards, %i[id project_id]

    change_column_null :boards, :key, true
    (%i[board_columns] + RECORD_TABLES).each { |table| change_column_null table, :project_id, true }
  end
end
