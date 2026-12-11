# frozen_string_literal: true

module PersonalTools
  class EnableRunner < Base
    include RunnerSupport

    tool do
      display_name "Enable Runner"
      description "Enable a disabled runner. Its status is then found by the next health check. #{RunnerSupport::SCOPE_NOTE}"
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
        runner = find_writable_runner!(scope, :enable?)
        raise Refusal, state_refusal(runner, "enabled") unless Runners::Interface.transition_runner!(runner, :enable)

        success(serialize_runner(runner.reload, scope: scope))
      end
    end
  end
end
