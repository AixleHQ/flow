# frozen_string_literal: true

module PersonalTools
  class UpdateRunner < Base
    include RunnerSupport

    NEVER_CHANGED = %w[runner_type integration_id].freeze

    tool do
      display_name "Update Runner"
      description "Edit a runner's name, limits, reuse_policy or config. config replaces the stored config as a " \
                  "whole: read get_runner first and send all of it. A changed reuse_policy retires the runner's " \
                  "idle environments. The type and the integration cannot be changed; create a new runner. " \
                  "#{RunnerSupport::SCOPE_NOTE} #{RunnerSupport::CONFIG_NOTE}"
      audience :user
      tags :runners
      param :project_id, type: :integer, description: RunnerSupport::PROJECT_ID_DESCRIPTION
      param :company_id, type: :integer, description: RunnerSupport::COMPANY_ID_DESCRIPTION
      param :runner_id, type: :integer, description: RunnerSupport::RUNNER_ID_DESCRIPTION, required: true
      param :name, type: :string, description: "Runner name."
      param :max_concurrency, type: :integer, description: "Sessions that may run at once."
      param :max_environments, type: :integer, description: "Environments that may exist at once."
      param :reuse_policy, type: :string, enum: Runner.reuse_policy.values.map(&:to_s),
                           description: "What happens to the workspace after a session."
      param :config, type: :object, description: "The whole config. See list_runner_types."
    end

    def execute
      refusing do
        scope = runner_scope!
        runner = find_writable_runner!(scope, :update?)
        fixed = NEVER_CHANGED.select { |key| params.key?(key) }
        if fixed.any?
          raise Refusal, "#{fixed.join(' and ')} cannot be changed after the runner is created; create a new runner"
        end

        runner.assign_attributes(attributes)
        return error(runner.errors.full_messages.to_sentence) unless Runners::Interface.save_runner(runner)

        success(serialize_runner(runner.reload, scope: scope))
      end
    end

    private

    def attributes
      given = params.slice(:name, :max_concurrency, :max_environments, :reuse_policy).to_h
      if params.key?(:config)
        raise Refusal, "config must be an object" unless params[:config].is_a?(Hash)

        given[:config] = params[:config].to_h
      end
      Runners::Interface.permitted_attributes(given, creating: false)
    end
  end
end
