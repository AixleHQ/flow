# frozen_string_literal: true

class BoardTaskDistributionService
  ColumnCount = Struct.new(:name, :count, keyword_init: true)

  Result = Struct.new(:columns, :total, keyword_init: true) do
    def to_h
      {
        columns: columns.map { |c| { name: c.name, count: c.count } },
        total: total
      }
    end
  end

  def initialize(company, project: nil, include_archived: false)
    @company = company
    @project = project
    @include_archived = include_archived
  end

  def call
    rows = columns_scope.in_project_order.select("board_columns.name", "(#{task_count_sql}) AS task_count")

    columns = rows.map { |row| ColumnCount.new(name: row.name, count: row.task_count.to_i) }
    total = columns.sum(&:count)

    Result.new(columns: columns, total: total)
  end

  private

  attr_reader :company, :project, :include_archived

  def columns_scope
    return project.board_columns if project

    BoardColumn.joins(:project).where(projects: { company_id: company.id }).order(:project_id)
  end

  def task_count_sql
    sql = "SELECT COUNT(*) FROM board_tasks WHERE board_tasks.board_column_id = board_columns.id"
    include_archived ? sql : "#{sql} AND board_tasks.archived_at IS NULL"
  end
end
