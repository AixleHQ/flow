# frozen_string_literal: true

# docs/design/agent-runtimes/DESIGN.md §3.3: the runner a workflow step declares
# (`steps.runner_id`, null means the run's runner) and the runner a step run
# resolved to, frozen when the step run is created (`step_runs.runner_id`, null
# means hosted). Like the other runner references the columns are nullable with
# no default, so every step reads as "the run's runner".
#
# Step runs of runs that are still open take the run's runner, which is what
# they would have launched on before this column existed.
#
# Neither table carries company_id, so the tenant rule is the model's
# (RunnerReference), as on workflow_runs.
class AddRunnerToStepsAndStepRuns < ActiveRecord::Migration[8.1]
  disable_ddl_transaction!

  TABLES = %i[steps step_runs].freeze

  def up
    TABLES.each do |table|
      add_column table, :runner_id, :bigint, if_not_exists: true
      add_index table, :runner_id, algorithm: :concurrently, if_not_exists: true
      add_foreign_key table, :runners, validate: false, if_not_exists: true
      validate_foreign_key table, :runners
    end

    execute <<~SQL.squish
      UPDATE step_runs
      SET runner_id = workflow_runs.runner_id
      FROM workflow_runs
      WHERE step_runs.workflow_run_id = workflow_runs.id
        AND workflow_runs.runner_id IS NOT NULL
        AND step_runs.runner_id IS NULL
    SQL
  end

  def down
    TABLES.each do |table|
      remove_foreign_key table, :runners, if_exists: true
      remove_column table, :runner_id, if_exists: true
    end
  end
end
