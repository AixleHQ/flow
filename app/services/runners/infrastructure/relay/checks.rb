# frozen_string_literal: true

module Runners
  module Infrastructure
    module Relay
      # The relay's reconcile pass (docs/design/agent-runtimes/runner-relay.md §8.2, §8.3):
      # one batched question for all the machines it has connected, and what each holds.
      #
      #   Runners::Infrastructure::Relay::Checks.valid([{ "environment_id" => 7, "session_id" => 123 }])  # => [true]
      #
      # A machine is valid when it is in service (`registered`, a `manual` machine, or `idle`, a
      # `coder` environment holding its session: RunnerEnvironment::IN_SERVICE_STATES), its runner is not revoked or deleted, the
      # company's `external_runners` flag is on, it still holds that session, and that
      # session has not ended or started finishing (`running` or `ready`: a route exists from
      # the moment the machine holds the session, and the edge refuses streams until `ready`).
      # The answers are in the order of the questions. Whatever is
      # unknown to the platform is `false`.
      module Checks
        module_function

        # Four queries however many machines are asked about.
        def valid(machines)
          environments = RunnerEnvironment.where(id: machines.pluck("environment_id")).index_by(&:id)
          held = TerminalSession.container_up.where(id: environments.values.filter_map(&:current_session_id)).ids.to_set
          live_runners = Runner.not_retired.where(id: environments.values.map(&:runner_id).uniq).ids.to_set
          companies = Company.where(id: environments.values.map(&:company_id).uniq).index_by(&:id)
          enabled = {}

          machines.map do |machine|
            environment = environments[machine["environment_id"]]
            next false unless environment&.in_service? && environment.current_session_id == machine["session_id"]
            next false unless held.include?(environment.current_session_id) && live_runners.include?(environment.runner_id)

            enabled.fetch(environment.company_id) do
              enabled[environment.company_id] = Feature.enabled?(:external_runners, company: companies[environment.company_id])
            end
          end
        end
      end
    end
  end
end
