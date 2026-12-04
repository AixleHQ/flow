# frozen_string_literal: true

# Per-project exceptions to a project-scoped feature flag
# (docs/architecture/feature-flags.md). They sit beside feature_flag_overrides
# (one row per company) and beat them.
class CreateFeatureFlagProjectOverrides < ActiveRecord::Migration[8.1]
  def change
    create_table :feature_flag_project_overrides do |t|
      t.references :feature_flag, null: false, foreign_key: { on_delete: :cascade }, index: false
      t.references :project, null: false, foreign_key: { on_delete: :cascade }
      t.boolean :enabled, null: false
      t.text :reason, null: false
      t.references :created_by, foreign_key: { to_table: :users, on_delete: :nullify }
      t.timestamps
      t.index %i[feature_flag_id project_id], unique: true, name: "idx_ff_project_overrides_flag_project"
    end
  end
end
