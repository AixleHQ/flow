# frozen_string_literal: true

module PersonalTools
  class GetRunner < Base
    include RunnerSupport

    tool do
      display_name "Get Runner"
      description "One runner in full: its config (the container options), reuse_policy, max_concurrency, " \
                  "max_environments, the integration of a coder runner, health facts and last seen. " \
                  "#{RunnerSupport::SCOPE_NOTE}"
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
        runner = find_readable_runner!(scope)
        success(serialize_runner(runner, scope: scope).merge(health: runner.health))
      end
    end
  end
end
