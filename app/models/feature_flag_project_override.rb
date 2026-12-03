# frozen_string_literal: true

# One project that is an exception to a project-scoped flag, beating its
# company's override and the global value. The reason is required, as for a
# company override (FeatureFlagOverride).
class FeatureFlagProjectOverride < ApplicationRecord
  belongs_to :feature_flag, inverse_of: :project_overrides
  belongs_to :project
  belongs_to :created_by, class_name: "User", optional: true

  validates :enabled, inclusion: { in: [ true, false ] }
  validates :reason, presence: true
  validates :project_id, uniqueness: { scope: :feature_flag_id }
  validate :flag_declared_and_project_scoped, on: :create

  private

  def flag_declared_and_project_scoped
    return if feature_flag.nil?

    definition = feature_flag.definition
    if definition.nil?
      errors.add(:feature_flag, "is not declared in config/feature_flags.yml")
    elsif !definition.project_scoped?
      errors.add(:feature_flag, "does not take project overrides")
    end
  end
end
