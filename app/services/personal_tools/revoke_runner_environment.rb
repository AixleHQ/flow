# frozen_string_literal: true

module PersonalTools
  class RevokeRunnerEnvironment < Base
    include RunnerSupport

    tool do
      display_name "Revoke Runner Environment"
      description "Destructive: revokes one machine or environment of a runner for good. Its credentials stop " \
                  "working and the session it holds ends. A machine's own cleanup is left to the operator. Ask " \
                  "the user first. #{RunnerSupport::SCOPE_NOTE}"
      audience :user
      tags :runners
      destructive
      param :project_id, type: :integer, description: RunnerSupport::PROJECT_ID_DESCRIPTION
      param :company_id, type: :integer, description: RunnerSupport::COMPANY_ID_DESCRIPTION
      param :runner_id, type: :integer, description: RunnerSupport::RUNNER_ID_DESCRIPTION, required: true
      param :environment_id, type: :integer, description: "Machine or environment id (from list_runner_environments).",
                             required: true
    end

    def execute
      refusing do
        scope = runner_scope!
        runner = find_writable_runner!(scope, :revoke?)
        environment = runner.environments.find_by(id: params[:environment_id])
        raise Base::NotFoundError, "Environment #{params[:environment_id]} not found in runner #{runner.id}" unless environment

        label = environment.label
        raise Refusal, "#{label} is already gone" unless Runners::Interface.revoke!(environment)

        success(revoked: true, runner_id: runner.id, environment_id: environment.id, label: label)
      end
    end
  end
end
