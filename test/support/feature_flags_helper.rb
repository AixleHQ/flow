# frozen_string_literal: true

# Feature flags in tests. Values are rows: with_feature creates them inside the
# test's transaction, which rolls back on its own. The test cache is a null
# store, so every read goes to the database. Tests use the flags
# config/feature_flags.yml declares: external_runners is company-scoped,
# coder_reap is global and has its own `env:` variable.
#
#   with_feature(:external_runners, true) { ... }                         # global value
#   with_feature(:external_runners, false, company: company) { ... }      # one company override
#   with_feature(:some_project_flag, true, project: project) { ... }      # one project override
#   with_project_flag_registry { |definition| ... }                      # board_ai_summary, project-scoped
#   stub_feature_env(:coder_reap, "off") { ... }                          # FEATURE_CODER_REAP
#   stub_feature_env(:coder_reap, "off", variable: "CODER_REAP_ENABLED") { ... }   # the flag's env:
#
# An ENV lock is a deployment fact, so it is the one thing a test substitutes:
# stub_feature_env goes through FeatureFlags.with, fiber-local and undone when
# its block ends. A test of the flag machinery itself builds its own Registry,
# EnvSource and Resolver instead.
module FeatureFlagsHelper
  extend ActiveSupport::Concern

  included do
    setup { reset_feature_flags! }
  end

  def reset_feature_flags!
    Current.feature_snapshot = nil
    Feature::REPORTED_UNKNOWN.clear
  end

  def with_feature(key, enabled, company: FeatureFlags::UNSET, project: FeatureFlags::UNSET)
    raise ArgumentError, "with_feature takes true or false, got #{enabled.inspect}" unless [ true, false ].include?(enabled)
    raise ArgumentError, "with_feature takes company: or project:, not both" unless company.equal?(FeatureFlags::UNSET) || project.equal?(FeatureFlags::UNSET)

    definition = FeatureFlags.registry.fetch(key)
    flag = FeatureFlag.find_or_create_by!(key: definition.key.to_s)
    if !project.equal?(FeatureFlags::UNSET)
      raise ArgumentError, "feature flag #{definition.key} does not take project overrides" unless definition.project_scoped?
      raise ArgumentError, "with_feature(..., project:) needs a project" if project.nil?

      override = flag.project_overrides.find_or_initialize_by(project: project)
      previous = override.new_record? ? nil : override.enabled
      override.update!(enabled: enabled, reason: "test")
    elsif company.equal?(FeatureFlags::UNSET)
      previous = flag.enabled
      flag.update!(enabled: enabled)
    else
      raise ArgumentError, "feature flag #{definition.key} is global: it has no company overrides" if definition.global?
      raise ArgumentError, "with_feature(..., company:) needs a company" if company.nil?

      override = flag.overrides.find_or_initialize_by(company: company)
      previous = override.new_record? ? nil : override.enabled
      override.update!(enabled: enabled, reason: "test")
    end

    # Inside an executor run the values its first check read would otherwise
    # hide the row written here.
    Current.feature_snapshot = nil
    yield
  ensure
    restore_feature(flag, company, project, previous) if flag
  end

  # No shipped flag is project-scoped, so a test of the project layer swaps in a
  # registry that declares one: `board_ai_summary`, scope project, default off.
  # `external_runners` stays declared as a company flag, as the shipped registry has it.
  # The shipped registry is back when the block ends (Mocha undoes the stub).
  # `client: true` makes it a client flag.
  def with_project_flag_registry(client: false)
    registry = FeatureFlags::Registry.new(
      { "board_ai_summary" => { "description" => "AI summary.", "owner" => "@AixleHQ/board", "kind" => "release",
                                "scope" => "project", "default" => false, "client" => client,
                                "remove_by" => Date.new(2027, 1, 31) },
        "external_runners" => { "description" => "Runners.", "owner" => "@AixleHQ/platform", "kind" => "release",
                                "scope" => "company", "default" => false, "client" => true,
                                "remove_by" => Date.new(2027, 1, 31) } },
      source: "test registry"
    )
    FeatureFlags.stubs(:registry).returns(registry)
    yield registry.fetch(:board_ai_summary)
  end

  # `variable` defaults to FEATURE_<KEY>; pass the flag's own `env:` variable to
  # simulate that one.
  def stub_feature_env(key, value, variable: nil, &)
    definition = FeatureFlags.registry.fetch(key)
    variable ||= definition.env_var
    raise ArgumentError, "#{variable} does not lock #{definition.key}" unless definition.env_vars.include?(variable)

    FeatureFlags.with(env: FeatureFlags.env_source.merge(variable => value), &)
  end

  private

  # Puts the value back when the block ends, so nested with_feature blocks
  # unwind in order; the transaction rollback removes the rows at the end.
  def restore_feature(flag, company, project, previous)
    if !project.equal?(FeatureFlags::UNSET)
      if previous.nil?
        flag.project_overrides.where(project: project).delete_all
      else
        flag.project_overrides.find_by!(project: project).update!(enabled: previous)
      end
    elsif company.equal?(FeatureFlags::UNSET)
      flag.update!(enabled: previous)
    elsif previous.nil?
      flag.overrides.where(company: company).delete_all
    else
      flag.overrides.find_by!(company: company).update!(enabled: previous)
    end
    Current.feature_snapshot = nil
  end
end
