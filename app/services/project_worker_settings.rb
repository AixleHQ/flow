# frozen_string_literal: true

# How projects get their company's workers: each one's priority, the workers
# guaranteed to it and the most it runs at once
# (docs/design/worker-priorities.md §4.1). A company admin sets them on the
# company's Workers page; outside SaaS a project's settings write one number as
# both, a reservation.
class ProjectWorkerSettings
  # Several projects at once, all or nothing. Errors come back keyed by the
  # project's id and the field (`"12.guaranteed"`), empty when everything was
  # saved. A changed priority starts whatever it now lets through.
  def self.update(changes, limits: true)
    errors = {}
    priority_changed = false

    ActiveRecord::Base.transaction do
      lowered_guarantees_first(changes).each do |project, values|
        settings = new(project)
        settings.apply(**values, limits: limits).each { |field, message| errors["#{project.id}.#{field}"] = message }
        priority_changed ||= settings.priority_changed?
      end
      raise ActiveRecord::Rollback if errors.any?
    end

    SessionAdmissionService.drain! if errors.empty? && priority_changed
    errors
  end

  # A raised guarantee is checked against what the other projects keep, so one
  # given up in the same save has to be given up first.
  def self.lowered_guarantees_first(changes)
    current = SessionConcurrencyLimit.for_projects.where(scope_id: changes.map { |project, _| project.id })
                                     .pluck(:scope_id, :guaranteed_sessions).to_h
    changes.sort_by { |project, values| values[:guaranteed].to_i - current[project.id].to_i }
  end
  private_class_method :lowered_guarantees_first

  def initialize(project)
    @project = project
  end

  attr_reader :project

  def priority_changed? = @priority_changed

  # Inside the caller's transaction. Errors keyed by field (`priority`,
  # `guaranteed`, `max`).
  def apply(priority:, guaranteed:, max:, limits:)
    project.worker_priority = priority if priority
    @priority_changed = project.worker_priority_changed?
    return { priority: project.errors[:worker_priority].to_sentence } unless project.save

    limits ? save_limits(guaranteed: guaranteed, max: max) : {}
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
