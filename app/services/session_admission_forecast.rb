# frozen_string_literal: true

# What the drain would do next with one company's queue, worked out on a
# read-only snapshot outside the writer lock: the order its waiting sessions
# start in, and why each one that the free workers do not cover is still
# waiting (docs/design/worker-priorities.md §6.5, §7.1).
#
# Nothing is written. SessionAdmissionService.drain! decides; this predicts,
# with the drain's own SessionAdmissionOrder, and a test holds the two to the
# same order. Sessions the drain would start now come first; the rest follow
# in the order the same ranking would start them as workers free up.
class SessionAdmissionForecast
  # `cause` is nil for a session the drain starts the next time it runs.
  Entry = Data.define(:admission, :position, :cause, :project_cap)

  CAUSES = %w[company_full project_max guaranteed_elsewhere].freeze

  def initialize(company_id)
    @company_id = company_id
  end

  attr_reader :company_id

  def waiting
    @waiting ||= forecast
  end

  def entry_for(session)
    waiting.find { |entry| entry.admission.terminal_session_id == session.id }
  end

  # The forecast a screen about one queued session reads. Nil where we do not
  # host, once the session has a worker, and for a session outside a project,
  # which queues per person.
  def self.for_session(session)
    return nil unless Deployment.saas?
    return nil if session.project_id.nil? || session.session_admission&.admitted_at

    new(session.project&.company_id)
  end

  def self.wait_for(session) = for_session(session)&.wait_for(session)

  # What a person looking at one queued session is told.
  def wait_for(session)
    entry = entry_for(session)
    entry && describe(entry)
  end

  # The same for the screens that list several sessions: one forecast for the
  # company, keyed by session id. Empty outside SaaS.
  def self.waits_by_session(company_id, session_ids)
    return {} unless Deployment.saas? && company_id && session_ids.any?

    forecast = new(company_id)
    wanted = session_ids.to_set
    forecast.waiting.each_with_object({}) do |entry, waits|
      id = entry.admission.terminal_session_id
      waits[id] = forecast.describe(entry) if wanted.include?(id)
    end
  end

  # Keyed by workflow run, for a board card: a run waits as far back as the
  # earliest of its sessions in the queue.
  def self.waits_by_run(company_id, run_ids)
    return {} unless Deployment.saas? && company_id && run_ids.any?

    forecast = new(company_id)
    wanted = run_ids.to_set
    ActiveRecord::Associations::Preloader.new(records: forecast.waiting.map(&:admission),
                                              associations: { terminal_session: :step_run }).call
    forecast.waiting.each_with_object({}) do |entry, waits|
      run_id = entry.admission.terminal_session.step_run&.workflow_run_id
      waits[run_id] ||= forecast.describe(entry) if wanted.include?(run_id)
    end
  end

  def describe(entry)
    { cause: entry.cause, position: entry.position, workers: workers, project_max: entry.project_cap }
  end

  # What the company may run right now. Nil when it has no limit.
  def workers
    return @workers if defined?(@workers)

    @workers = Billing::EffectiveCapacity.for_company(company_id)
  end

  # The sessions holding a worker, longest first.
  def running
    SessionAdmission.occupied.of_company(company_id).order(:admitted_at, :id)
  end

  private

  def queued
    SessionAdmission.queued.of_company(company_id).includes(:session_admission_pool).order(:id)
  end

  def forecast
    queue = company_id ? queued.to_a : []
    return [] if queue.empty?

    pools = queue.map(&:session_admission_pool).uniq
    budget = SessionAdmissionBudget.new(pools.map(&:key))
    caps = pools.to_h { |pool| [ pool.id, project_cap(pool) ] }
    room = open_slots(pools, caps)
    order = SessionAdmissionOrder.new(pools: pools, queues: queue.group_by(&:session_admission_pool_id),
                                      room: room, budget: budget)

    starting = []
    while (admission = order.next_admission)
      order.granted!(admission)
      starting << [ admission, nil ]
    end
    causes = pools.to_h { |pool| [ pool.id, blocking_cause(budget, room, pool, caps[pool.id]) ] }
    waiting = order.remaining.map { |admission| [ admission, causes[admission.session_admission_pool_id] ] }

    (starting + waiting).each_with_index.map do |(admission, cause), index|
      Entry.new(admission: admission, position: index + 1, cause: cause,
                project_cap: caps[admission.session_admission_pool_id])
    end
  end

  # A project whose cap is the company's whole limit (no maximum of its own,
  # where we host) is held back by the company, not by its cap.
  def blocking_cause(budget, room, pool, cap)
    unless room[pool.id].positive?
      return cap && (workers.nil? || cap < workers) ? "project_max" : "company_full"
    end
    return nil if budget.clamp(room[pool.id], pool.key).positive?

    budget.company_full?(pool.key) ? "company_full" : "guaranteed_elsewhere"
  end

  def project_cap(pool)
    project_id = SessionAdmissionBudget::POOL_KEY.match(pool.key)&.[](1)
    project_id ? SessionAdmissionPolicy.project_cap(project_id.to_i, company_id) : pool.limit
  end

  def open_slots(pools, caps)
    occupied = SessionAdmission.occupied.where(session_admission_pool_id: pools.map(&:id))
                               .group(:session_admission_pool_id).count
    pools.to_h do |pool|
      cap = caps[pool.id] || SessionAdmissionPool::UNBOUNDED_LIMIT
      [ pool.id, [ cap - occupied.fetch(pool.id, 0), 0 ].max ]
    end
  end
end
