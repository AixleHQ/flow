# frozen_string_literal: true

module PersonalTools
  class CheckRunner < Base
    include RunnerSupport

    tool do
      display_name "Check Runner"
      description "Run the runner's connection and health check now (a coder runner calls its Coder host) and " \
                  "return the status it found. A disabled or revoked runner is not checked. " \
                  "#{RunnerSupport::SCOPE_NOTE}"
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
        runner = find_writable_runner!(scope, :check?)
        raise Refusal, state_refusal(runner, "checked") unless runner.live?

        changed = Runners::Interface.check_runner!(runner)
        success(runner_id: runner.id, status: runner.status.to_s, status_reason: runner.status_reason,
                changed: changed, last_seen_at: runner.last_seen_at, health: runner.health)
      end
    end
  end
end
