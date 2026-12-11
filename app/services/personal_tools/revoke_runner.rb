# frozen_string_literal: true

module PersonalTools
  class RevokeRunner < Base
    include RunnerSupport

    tool do
      display_name "Revoke Runner"
      description "Destructive: revokes the runner for good. Its credentials stop working, its running sessions " \
                  "end and its machines are cut off; a machine must be registered again on a new runner. Ask the " \
                  "user first. #{RunnerSupport::SCOPE_NOTE}"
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
        runner = find_writable_runner!(scope, :revoke?)
        raise Refusal, state_refusal(runner, "revoked") unless runner.may_revoke?

        Runners::Interface.revoke_runner!(runner)
        success(serialize_runner(runner.reload, scope: scope))
      end
    end
  end
end
