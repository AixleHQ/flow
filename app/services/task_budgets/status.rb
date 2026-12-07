# frozen_string_literal: true

module TaskBudgets
  # A task's entries with the stored spend, for the card and the task page. Spend is
  # the task's row; no row means zero.
  module Status
    module_function

    def for(task) = entries_by_task([ task ]).fetch(task.id)

    # Hands every task its entries (BoardTask#budget_entries), in three queries
    # however many tasks: the tasks' rows, the projects' default rows and the
    # workflows' names. Returns the tasks.
    def preload(tasks)
      by_id = tasks.index_by(&:id)
      entries_by_task(tasks).each { |id, entries| by_id.fetch(id).budget_entries = entries }
      tasks
    end

    def entries_by_task(tasks)
      tasks = tasks.to_a
      return {} if tasks.empty?

      rows = TaskBudget.where(board_task_id: tasks.map(&:id)).group_by(&:board_task_id)
      project_ids = Board.where(id: tasks.map(&:board_id).uniq).pluck(:id, :project_id).to_h
      defaults = TaskBudgetDefault.where(project_id: project_ids.values.uniq).group_by(&:project_id)
      workflow_ids = (rows.values.flatten + defaults.values.flatten).filter_map(&:workflow_id).uniq
      names = Workflow.where(id: workflow_ids).pluck(:id, :name).to_h

      tasks.to_h do |task|
        task_rows = rows.fetch(task.id, [])
        by_workflow = task_rows.index_by(&:workflow_id)
        entries = Resolver.entries(
          task_rows: task_rows, default_rows: defaults.fetch(project_ids[task.board_id], []), workflow_names: names,
          spend: ->(workflow_id, measure) { by_workflow[workflow_id]&.spend(measure) || 0 }
        )
        [ task.id, entries ]
      end
    end
  end
end
