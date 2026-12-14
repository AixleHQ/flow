# frozen_string_literal: true

# Moves the Workflow Catalog into company templates in the background
# (Templates::MoveWorkflowCatalogJob, docs/design/company-templates.md §8). Delayed so the new
# release's workers, not the old ones still rolling out, take it. Goes, with the job, one
# release later.
class MoveWorkflowCatalogToCompanyTemplates < ActiveRecord::Migration[8.1]
  ROLLOUT = 15.minutes

  def up
    Templates::MoveWorkflowCatalogJob.set(wait: ROLLOUT).perform_later
  end

  def down; end
end
