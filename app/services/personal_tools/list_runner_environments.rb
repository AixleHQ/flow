# frozen_string_literal: true

module PersonalTools
  class ListRunnerEnvironments < Base
    include RunnerSupport

    tool do
      display_name "List Runner Environments"
      description "List a runner's machines (a manual runner: state, version, last heard, auto_update, facts) or " \
                  "its environments (a coder runner: state and reason, the session each holds, workspace_url). " \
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
        rows = Runners::Interface.list_environments(runner).includes(:created_by, :current_session).order(:id)

        if runner.provisioned?
          success(runner_id: runner.id, kind: "environments", items: rows.map { |row| serialize_environment(row) })
        else
          success(runner_id: runner.id, kind: "machines", items: rows.map { |row| serialize_machine(row) })
        end
      end
    end

    private

    def serialize_machine(machine)
      { id: machine.id, key: machine.key, display_name: machine.display_name, os: machine.os, arch: machine.arch,
        state: machine.display_state, state_reason: machine.state_reason,
        session_id: machine.current_session_id, runner_version: machine.runner_version,
        last_heartbeat_at: machine.last_heartbeat_at, auto_update: machine.auto_update,
        first_seen_ip: machine.first_seen_ip, revoked_by_operator: machine.revoked_by_operator?,
        created_by_name: machine.created_by&.name, created_at: machine.created_at, facts: machine.facts }
    end

    def serialize_environment(environment)
      { id: environment.id, key: environment.key, state: environment.state.to_s,
        state_reason: environment.state_reason, busy: environment.busy?,
        session_id: environment.current_session_id, session_project_id: environment.current_session&.project_id,
        runner_version: environment.runner_version, last_heartbeat_at: environment.last_heartbeat_at,
        workspace_url: environment.workspace_url, created_at: environment.created_at }
    end
  end
end
