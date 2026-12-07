# frozen_string_literal: true

module PersonalTools
  class ListGates < Base
    tool do
      display_name "List Gates"
      description "List the gates on a board task — what a task reported as `pending_gates` " \
                  "actually is. Gates are CI gates (GitHub checks/workflow, GitLab pipeline, Azure DevOps " \
                  "build/policies, Bitbucket pull-request statuses) " \
                  "created and resolved by incoming CI webhooks, so there is deliberately no " \
                  "tool to create or resolve one by hand. A gate whose webhook never arrives is " \
                  "reconciled against the CI provider and, once past its TTL or unreadable, ends " \
                  "up `stale` with a diagnostic_reason and a reconciliation_log; use delete_gate " \
                  "to clear one by hand."
      audience :user
      tags :board
      read_only
      param :project_id, type: :integer, description: "Project id.", required: true
      param :task_number, type: :integer, description: TASK_NUMBER_PARAM
      param :task_id, type: :integer, description: TASK_ID_PARAM
    end

    def execute
      project = find_project!
      authorize!(project.board, :show?, policy: Web::Company::Projects::Board::TasksPolicy, project: project)
      task = find_task(project.board&.board_tasks)
      return error(task_not_found) unless task

      rows = task.gates.includes(:creator, :on_pass_column, :on_fail_column).order(:created_at).map { |gate| Gates::ToolRow.call(gate) }
      success(task_id: task.id, task_number: task.number, gates: rows)
    end
  end
end
