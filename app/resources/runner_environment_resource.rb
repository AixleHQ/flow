# frozen_string_literal: true

# An environment of a runner whose environments the platform makes (`coder`), as the runner
# page lists it under Environments (docs/design/agent-runtimes/runner-coder.md §12): its
# state with the reason, the session it holds, when it was last heard, the version of the
# runner on it and where its workspace is. A `manual` runner's machines are
# RunnerMachineResource.
#
#   RunnerEnvironmentResource.new(Runners::Interface.list_environments(runner)).to_h
class RunnerEnvironmentResource < ApplicationResource
  typelize_from RunnerEnvironment

  attributes :id, :key, :state_reason, :runner_version, :last_heartbeat_at, :created_at

  # The state as the machine has it: `idle` with a session is `busy` on the page.
  typelize "'provisioning' | 'booting' | 'idle' | 'failed' | 'tearing_down' | 'gone'"
  attribute :state do |environment|
    environment.state.to_s
  end

  typelize "boolean"
  attribute :busy, &:busy?

  # The session that holds it. A session of a project is shown inside it, a company's own on its own page.
  typelize "number | null"
  attribute :session_id do |environment|
    environment.current_session_id
  end

  typelize "number | null"
  attribute :session_project_id do |environment|
    environment.current_session&.project_id
  end

  typelize "string | null"
  attribute :workspace_url, &:workspace_url
end
