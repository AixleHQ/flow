# frozen_string_literal: true

# Tells a company's admins that its queue waits behind an interactive session: every worker
# is busy, a session has waited WAIT for one, and an interactive session has held one at
# least as long. It closes once either stops being true
# (docs/design/worker-priorities.md §8.1).
#
# It reads the queue alone and does not judge whether the person is still there: a quiet
# terminal looks the same when they read code in the IDE and when they left.
class WorkerQueueNotice
  KIND = "workers.held_up"
  WAIT = 15.minutes
  # A queue that clears and fills again all day is told about once an hour, not each time.
  REPEAT_AFTER = 1.hour

  # Every minute, from Activities::Session::ReconcileAdmissionsActivity.
  def self.check(now: Time.current)
    return unless Deployment.saas?

    Company.where(id: waiting_company_ids(now) | open.distinct.pluck(:subject_id)).find_each do |company|
      new(company, now: now).check
    rescue StandardError => e
      Rails.logger.error("[WorkerQueueNotice] company #{company.id}: #{e.class}: #{e.message}")
      Rails.error.report(e, handled: true, context: { company_id: company.id })
    end
  end

  def self.told?(company, now: Time.current)
    notices = Notification.where(subject: company, kind: KIND)
    notices.where(resolved_at: nil).or(notices.where(last_occurred_at: (now - REPEAT_AFTER)..)).exists?
  end

  def self.waiting_company_ids(now)
    SessionAdmission.queued.joins(terminal_session: :project).where(created_at: ..(now - WAIT))
                    .distinct.pluck("projects.company_id")
  end

  def self.open = Notification.where(subject_type: "Company", kind: KIND, resolved_at: nil)
  private_class_method :waiting_company_ids, :open

  def initialize(company, now: Time.current)
    @company = company
    @now = now
  end

  def check
    if waits.empty? || holders.empty?
      Notifications.resolve(KIND, subject: company)
    elsif longest_wait >= WAIT && !self.class.told?(company, now: now)
      Notifications.publish(KIND, subject: company, company: company, waiting: waits.size,
                                  longest_wait: minutes(longest_wait), workers: forecast.workers,
                                  holders: holders.map { |admission| holder(admission) })
    end
  end

  private

  attr_reader :company, :now

  def forecast = @forecast ||= SessionAdmissionForecast.new(company.id)

  def waits = @waits ||= forecast.waiting.select { |entry| entry.cause == "company_full" }.map(&:admission)

  def longest_wait = now - waits.map(&:created_at).min

  def holders
    @holders ||= forecast.running.where(admitted_at: ..(now - WAIT)).includes(terminal_session: %i[user step_run])
                         .select { |admission| Sessions::Suspension.possible?(admission.terminal_session) }
  end

  def holder(admission)
    session = admission.terminal_session
    { name: session.user.name, held: minutes(now - admission.admitted_at), page_agent: session.page_agent? }
  end

  def minutes(duration) = (duration / 60).floor
end
