# frozen_string_literal: true

# Column names become unique in a project, compared by lower(btrim(name)). The
# first column of each name keeps it; each later one gets " 2", " 3", skipping a
# name the project already uses. Renamed columns stay renamed on rollback.
class RenameDuplicateBoardColumnNames < ActiveRecord::Migration[8.1]
  def up
    say "renamed #{rename_duplicates} columns whose name another column of their project already had"
  end

  def down; end

  def rename_duplicates
    project_ids = connection.select_values(<<~SQL.squish)
      SELECT boards.project_id FROM board_columns JOIN boards ON boards.id = board_columns.board_id
      GROUP BY boards.project_id, lower(btrim(board_columns.name)) HAVING COUNT(*) > 1
    SQL

    project_ids.uniq.sum { |project_id| rename_in_project(project_id) }
  end

  private

  def rename_in_project(project_id)
    columns = connection.select_rows(<<~SQL.squish)
      SELECT board_columns.id, btrim(board_columns.name), lower(btrim(board_columns.name))
      FROM board_columns JOIN boards ON boards.id = board_columns.board_id
      WHERE boards.project_id = #{Integer(project_id)}
      ORDER BY boards.created_at, boards.id, board_columns.position, board_columns.id
    SQL
    taken = columns.to_set { |_id, _name, key| key }
    seen = Set.new

    columns.count do |id, name, key|
      next false if seen.add?(key)

      suffix = (2..).find { |n| !taken.include?("#{key} #{n}") }
      taken << "#{key} #{suffix}"
      connection.exec_update("UPDATE board_columns SET name = #{connection.quote("#{name} #{suffix}")} WHERE id = #{Integer(id)}")
      true
    end
  end
end
