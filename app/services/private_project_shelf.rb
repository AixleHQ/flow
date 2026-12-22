# frozen_string_literal: true

# A project stays with an owner who leaves the company when nobody its visibility
# lets in can take it: a private one, or one open to the owners while there is no
# other (docs/design/project-visibility.md). Nothing may keep working in it unseen:
# its triggers go off and its runs are cancelled. Coming back to the company gives
# the owner the project as it was left, triggers still off.
class PrivateProjectShelf
  def initialize(project)
    @project = project
  end

  def shelve!
    switch_off_triggers
    cancel_runs
  end

  private

  attr_reader :project

  # One at a time and with update!, so each schedule is taken off its Temporal
  # Schedule (TriggerBinding's reconcile callback). One that fails stays logged
  # rather than keeping the others on.
  def switch_off_triggers
    TriggerBinding.where(project_id: project.id, enabled: true).find_each do |binding|
      binding.update!(enabled: false)
    rescue StandardError => e
      Rails.logger.error("[PrivateProjectShelf] project=#{project.id} trigger=#{binding.id} left on: #{e.class}: #{e.message}")
    end
  end

  def cancel_runs
    project.workflow_runs.active.find_each do |run|
      WorkflowService.cancel(run: run)
    rescue StandardError => e
      Rails.logger.error("[PrivateProjectShelf] project=#{project.id} run=#{run.id} not cancelled: #{e.class}: #{e.message}")
    end
  end
end
