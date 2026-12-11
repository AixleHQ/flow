# frozen_string_literal: true

module PersonalTools
  class AddRunnerMachine < Base
    include RunnerSupport

    tool do
      display_name "Add Runner Machine"
      description "Tell how to add a machine to a manual runner: returns the runner's page, where the user presses " \
                  "Add machine. The registration token and the install command are secrets and are never " \
                  "returned over MCP. Only a runner that is not retired and whose machines an operator registers " \
                  "takes one. #{RunnerSupport::SCOPE_NOTE}"
      audience :user
      tags :runners
      read_only
      param :project_id, type: :integer, description: RunnerSupport::PROJECT_ID_DESCRIPTION
      param :company_id, type: :integer, description: RunnerSupport::COMPANY_ID_DESCRIPTION
      param :runner_id, type: :integer, description: RunnerSupport::RUNNER_ID_DESCRIPTION, required: true
    end

    def execute
      refusing do
        scope = runner_scope!
        runner = find_writable_runner!(scope, :registration_token?)
        raise Refusal, "A #{runner.status} runner takes no machine" if runner.retired?
        raise Refusal, "Only a manual runner registers machines" if runner.provisioned?

        success(runner_id: runner.id, runner_url: runner_page_url(runner, scope),
                instructions: "Open the runner's page and press Add machine. The registration token and the " \
                              "install command are shown there once.")
      end
    end
  end
end
