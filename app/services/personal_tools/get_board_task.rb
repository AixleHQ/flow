# frozen_string_literal: true

module PersonalTools
  class GetBoardTask < Base
    tool do
      display_name "Get Board Task"
      description "Return full details for a board task, by task_id or by task_number (the #N shown on the " \
                  "board), including description, tags, comment count and the files attached to it " \
                  "(read one with read_asset, source task)."
      audience :user
      tags :board
      read_only
      returns "ToolOutputs::BoardTaskDetailResource"
      param :project_id, type: :integer, description: "Project id.", required: true
      param :task_number, type: :integer, description: TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: TASK_ID_PARAM
    end

    def execute
      project = find_project!
      authorize!(project.board, :show?, policy: Web::Company::Projects::Board::TasksPolicy, project: project)
      task = find_task(project.board&.board_tasks&.includes(:workflow_runs, :gates))
      return error(task_not_found) unless task

      success(ToolOutputs::BoardTaskDetailResource.new(task, params: { snake_keys: true }).to_h)
    end
  end
end
