# frozen_string_literal: true

# Task budgets (docs/design/task-budgets.md §4): the defaults of a project and the
# limits and stored spend of a task, both per workflow (null = the whole task).
class CreateTaskBudgets < ActiveRecord::Migration[8.1]
  MEASURES = %w[time cost tokens runs].freeze

  def change
    create_table :task_budget_defaults do |t|
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.references :workflow, foreign_key: { on_delete: :cascade }
      MEASURES.each { |measure| t.bigint "#{measure}_budget" }
      t.timestamps
      t.index :project_id, unique: true, where: "workflow_id IS NULL", name: "index_task_budget_defaults_whole_task"
      t.index %i[project_id workflow_id], unique: true, where: "workflow_id IS NOT NULL",
                                          name: "index_task_budget_defaults_per_workflow"
    end

    create_table :task_budgets do |t|
      t.references :board_task, null: false, foreign_key: { on_delete: :cascade }
      t.references :workflow, foreign_key: { on_delete: :cascade }
      MEASURES.each { |measure| t.bigint "#{measure}_budget" }
      MEASURES.each { |measure| t.boolean "#{measure}_unlimited", null: false, default: false }
      MEASURES.each { |measure| t.bigint "#{measure}_spend", null: false, default: 0 }
      t.timestamps
      t.index :board_task_id, unique: true, where: "workflow_id IS NULL", name: "index_task_budgets_whole_task"
      t.index %i[board_task_id workflow_id], unique: true, where: "workflow_id IS NOT NULL",
                                             name: "index_task_budgets_per_workflow"
    end

    MEASURES.each do |measure|
      add_check_constraint :task_budget_defaults, "#{measure}_budget IS NULL OR #{measure}_budget > 0",
                           name: "task_budget_defaults_#{measure}_positive"
      add_check_constraint :task_budgets, "#{measure}_budget IS NULL OR #{measure}_budget > 0",
                           name: "task_budgets_#{measure}_positive"
      add_check_constraint :task_budgets, "NOT #{measure}_unlimited OR #{measure}_budget IS NULL",
                           name: "task_budgets_#{measure}_unlimited_exclusive"
    end
  end
end
