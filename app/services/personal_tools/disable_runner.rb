# frozen_string_literal: true

module PersonalTools
  class DisableRunner < Base
    include RunnerSupport

    tool do
      display_name "Disable Runner"
      description "Disable a runner: no new session goes to it, and its machines are kept. A running session is not ended. Enable it again later. #{RunnerSupport::SCOPE_NOTE}"
      audience :user
      tags :runners
      idempotent
      param :project_id, type: :integer, description: RunnerSupport::PROJECT_ID_DESCRIPTION
      param :company_id, type: :integer, description: RunnerSupport::COMPANY_ID_DESCRIPTION
      param :runner_id, type: :integer, description: RunnerSupport::RUNNER_ID_DESCRIPTION, required: true
    end

    def execute
      refusing do
        scope = runner_scope!
        runner = find_writable_runner!(scope, :disable?)
        raise Refusal, state_refusal(runner, "disabled") unless Runners::Interface.transition_runner!(runner, :disable)

        success(serialize_runner(runner.reload, scope: scope))
      end
    end
  end
end
