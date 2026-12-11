# frozen_string_literal: true

module PersonalTools
  class CreateRunner < Base
    include RunnerSupport

    tool do
      display_name "Create Runner"
      description "Create a runner: a machine pool (manual) or a Coder integration (coder) that agent sessions run " \
                  "on. Read list_runner_types first for the types and the config schema. The type and the " \
                  "integration cannot be changed afterwards. A coder runner needs integration_id (from " \
                  "list_integrations). Needs a company admin (company runner) or a company admin or the project " \
                  "owner (project runner). #{RunnerSupport::SCOPE_NOTE} #{RunnerSupport::CONFIG_NOTE}"
      audience :user
      tags :runners
      param :project_id, type: :integer, description: RunnerSupport::PROJECT_ID_DESCRIPTION
      param :company_id, type: :integer, description: RunnerSupport::COMPANY_ID_DESCRIPTION
      param :name, type: :string, description: "Runner name, unique within its project or company.", required: true
      param :runner_type, type: :string, description: "Runner type, from list_runner_types.", required: true
      param :integration_id, type: :integer, description: "Coder integration id, for a coder runner."
      param :max_concurrency, type: :integer, description: "Sessions that may run at once (the form starts at 1).", required: true
      param :max_environments, type: :integer, description: "Environments that may exist at once (types that make their own)."
      param :reuse_policy, type: :string, enum: Runner.reuse_policy.values.map(&:to_s),
                           description: "What happens to the workspace after a session. Each type takes some of them; its default applies when omitted."
      param :config, type: :object, description: "Type-specific settings. See list_runner_types."
    end

    def execute
      refusing do
        scope = runner_scope!
        authorize_runner!(scope, :create?)

        runner = new_runner(scope)
        runner.assign_attributes(attributes_for(scope))
        return error(runner.errors.full_messages.to_sentence) unless Runners::Interface.save_runner(runner)

        success(serialize_runner(runner.reload, scope: scope))
      end
    end

    private

    def new_runner(scope)
      if scope.project
        scope.project.runners.new(company: scope.company, created_by: user)
      else
        scope.company.runners.new(project: nil, created_by: user)
      end
    end

    def attributes_for(scope)
      attributes = Runners::Interface.permitted_attributes(raw_attributes, creating: true)
      integration_id = attributes.delete(:integration_id)
      attributes[:integration] = find_integration!(scope, integration_id) if integration_id.present?
      attributes
    end

    def raw_attributes
      attributes = params.slice(:name, :runner_type, :integration_id, :max_concurrency, :max_environments, :reuse_policy).to_h
      attributes[:config] = config_param if params.key?(:config)
      attributes.symbolize_keys.compact
    end

    def config_param
      raise Refusal, "config must be an object" unless params[:config].is_a?(Hash)

      params[:config].to_h
    end

    # The integrations the page's picker offers, so another tenant's reads as not found.
    def find_integration!(scope, id)
      integration = Integration.coder_for_runner(company: scope.company, project: scope.project).find_by(id: id)
      raise Base::NotFoundError, "Coder integration #{id} not found (see list_integrations)" unless integration

      integration
    end
  end
end
