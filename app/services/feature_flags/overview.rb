# frozen_string_literal: true

module FeatureFlags
  # What /admin/feature_flags reports for every declared flag, resolved against
  # the rows as committed now rather than the cached values, so an admin sees
  # the change they just made.
  class Overview
    # `resolution` is the value a company or project without an override gets.
    Row = Data.define(:definition, :flag, :env_value, :env_variable, :resolution, :overrides_on, :overrides_off,
                      :project_overrides_on, :project_overrides_off) do
      def locked? = !env_value.nil?
      # The variable that locks it, or every variable that could.
      def env_vars = locked? ? [ env_variable ] : definition.env_vars
      def global = flag&.enabled
      def past_remove_by?(today = Date.current) = definition.release? && definition.remove_by < today
    end

    attr_reader :resolver

    def initialize(registry: FeatureFlags.registry, env: FeatureFlags.env_source)
      @registry = registry
      @env = env
      @resolver = Resolver.new(registry: registry, env: env, snapshot: FeatureFlag.load_snapshot)
      @flags = FeatureFlag.all.index_by(&:key)
      @counts = FeatureFlagOverride.group(:feature_flag_id, :enabled).count
      @project_counts = FeatureFlagProjectOverride.group(:feature_flag_id, :enabled).count
    end

    def rows = @registry.definitions.sort_by { |definition| definition.key.to_s }.map { |definition| row(definition.key) }

    def row(key)
      definition = @registry.fetch(key)
      flag = @flags[definition.key.to_s]
      resolution = resolve_without_overrides(key, definition)
      Row.new(definition: definition, flag: flag, env_value: @env.value_for(key), env_variable: @env.variable_for(key),
              resolution: resolution, overrides_on: count(flag, true), overrides_off: count(flag, false),
              project_overrides_on: count(flag, true, @project_counts), project_overrides_off: count(flag, false, @project_counts))
    end

    private

    def count(flag, enabled, counts = @counts) = flag ? counts.fetch([ flag.id, enabled ], 0) : 0

    def resolve_without_overrides(key, definition)
      if definition.project_scoped?
        @resolver.resolve(key, company: nil, project: nil)
      elsif definition.company_scoped?
        @resolver.resolve(key, company: nil)
      else
        @resolver.resolve(key)
      end
    end
  end
end
