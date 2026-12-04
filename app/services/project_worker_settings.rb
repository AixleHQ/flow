# frozen_string_literal: true

# How one project gets its company's workers: its priority, the workers
# guaranteed to it and the most it runs at once
# (docs/design/worker-priorities.md §4.1). A company admin sets them on the
# company's Workers page; outside SaaS a project's settings write one number as
# both, a reservation.
#
# Errors come back keyed by field (`priority`, `guaranteed`, `max`), empty
# when everything was saved.
class ProjectWorkerSettings
  def initialize(project)
    @project = project
  end

  attr_reader :project

  # All or nothing. A changed priority starts whatever it now lets through.
  def update(priority:, guaranteed:, max:, limits: true)
    errors = {}
    priority_changed = false

    ActiveRecord::Base.transaction do
      project.worker_priority = priority if priority
      priority_changed = project.worker_priority_changed?
      errors[:priority] = project.errors[:worker_priority].to_sentence unless project.save
      errors.merge!(save_limits(guaranteed: guaranteed, max: max)) if limits && errors.empty?
      raise ActiveRecord::Rollback if errors.any?
    end

    SessionAdmissionService.drain! if errors.empty? && priority_changed
    errors
  end

  # Neither number means the project has no row: it is guaranteed nothing and
  # capped by the default.
  def save_limits(guaranteed:, max:)
    record = SessionConcurrencyLimit.find_by(scope_type: "Project", scope_id: project.id)
    if guaranteed.nil? && max.nil?
      record&.destroy
      return {}
    end

    record ||= SessionConcurrencyLimit.new(scope_type: "Project", scope_id: project.id)
    record.assign_attributes(guaranteed_sessions: guaranteed, max_sessions: max)
    # The mark asks for a review of the numbers; a save that keeps them keeps it.
    if record.will_save_change_to_guaranteed_sessions? || record.will_save_change_to_max_sessions?
      record.set_before_split = false
    end
    return {} if record.save

    errors = {
      guaranteed: record.errors[:guaranteed_sessions].to_sentence.presence,
      max: record.errors[:max_sessions].to_sentence.presence
    }.compact
    errors.presence || { guaranteed: record.errors.full_messages.to_sentence }
  end
end
