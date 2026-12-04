# frozen_string_literal: true

module FeatureFlags
  # Resolves a flag from the registry, the ENV layer and a snapshot of runtime
  # values (FeatureFlag.load_snapshot), with no I/O: the first layer that is set
  # wins, in the order
  #
  #   ENV > project override > company override > global admin value > declared default
  #
  # A company-scoped flag needs `company:` (nil is legal and skips the company
  # layer). A project-scoped flag needs `project:` (nil is legal and skips the
  # project layer) and also reads company overrides: `company:` defaults to the
  # project's company (an explicit `company:` wins), and a company-level read
  # passes `company:` with `project: nil`. A global flag refuses both. An undeclared key raises
  # UnknownFlag.
  class Resolver
    def initialize(registry:, env:, snapshot:)
      @registry = registry
      @env = env
      @snapshot = snapshot
    end

    def resolve(key, company: UNSET, project: UNSET)
      definition = @registry.fetch(key)
      check_arguments!(definition, company, project)

      source, value = layers(definition, company, project).find { |_, layer_value| !layer_value.nil? }
      Resolution.new(key: definition.key, value: value, source: source,
                     env_var: @env.variable_for(definition.key) || definition.env_var)
    end

    private

    def check_arguments!(definition, company, project)
      if definition.project_scoped?
        check_project_argument!(definition, project)
      elsif definition.takes_company_overrides? && company.equal?(UNSET)
        raise ArgumentError, "feature flag #{definition.key} is company-scoped: pass company: " \
                             "(nil when there is no company context)"
      elsif definition.global? && !company.equal?(UNSET)
        raise ArgumentError, "feature flag #{definition.key} is global: do not pass company:"
      end
      return if definition.project_scoped? || project.equal?(UNSET)

      raise ArgumentError, "feature flag #{definition.key} is #{definition.scope}-scoped: do not pass project:"
    end

    def check_project_argument!(definition, project)
      if project.equal?(UNSET)
        raise ArgumentError, "feature flag #{definition.key} is project-scoped: pass project: " \
                             "(nil when there is no project context)"
      end
    end

    def layers(definition, company, project)
      values = @snapshot.fetch(definition.key, {})
      company_id = company_id_for(definition, company, project)
      project_override = values.dig(:project_overrides, project.id) if definition.project_scoped? && !project.nil?
      company_override = values.dig(:overrides, company_id) unless company_id.nil?
      { env: @env.value_for(definition.key), project: project_override, company: company_override,
        global: values[:global], default: definition.default }
    end

    def company_id_for(definition, company, project)
      return unless definition.takes_company_overrides?
      return company&.id unless company.equal?(UNSET)

      project&.company_id
    end
  end
end
