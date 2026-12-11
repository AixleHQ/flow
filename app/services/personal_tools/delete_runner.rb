# frozen_string_literal: true

module PersonalTools
  class DeleteRunner < Base
    include RunnerSupport

    tool do
      display_name "Delete Runner"
      description "Destructive: deletes the runner and revokes it in the same write. Its credentials stop working, " \
                  "its running sessions end and its machines are cut off. Workflows and past sessions keep " \
                  "naming it. Ask the user first. #{RunnerSupport::SCOPE_NOTE}"
      audience :user
      tags :runners
      destructive
      param :project_id, type: :integer, description: RunnerSupport::PROJECT_ID_DESCRIPTION
      param :company_id, type: :integer, description: RunnerSupport::COMPANY_ID_DESCRIPTION
      param :runner_id, type: :integer, description: RunnerSupport::RUNNER_ID_DESCRIPTION, required: true
    end

    def execute
      refusing do
        scope = runner_scope!
        runner = find_writable_runner!(scope, :destroy?)

        Runners::Interface.delete_runner!(runner)
        success(deleted: true, runner_id: runner.id)
      end
    end
  end
end
