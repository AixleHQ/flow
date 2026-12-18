# frozen_string_literal: true

module InternalTools
  class BoardGetTaskAnalytics < Base
    tool do
      display_name "Board Get Task Analytics"
      description "Return what the task's Analytics tab shows: cost, tokens and time totals, its Waits " \
                  "(gates) with how long each lasted, the breakdown by workflow (cost, tokens, duration), " \
                  "and the platform tools its agents called, in total and for each workflow and step, " \
                  "with calls, failures and duration. Takes a task number; without one it reads the " \
                  "task this run is attached to. Scoped to this session's own project."
      tags :board_supervision
      read_only
      param :task_number, type: :integer, description: Tools::TaskLookup::TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: Tools::TaskLookup::TASK_ID_PARAM
    end

    def execute
      project = BoardContextResolver.project(session)
      return error("No project in the current context") unless project

      task = find_task(project.board_tasks, default_id: workflow_run&.board_task_id)
      return error(task_not_found) unless task

      analytics = TaskStatisticsResource.new(TaskStatisticsService.new(task: task).call).to_h
      success({ task_id: task.id, task_number: task.number, task_title: task.title, analytics: analytics }.to_json)
    end
  end
end
