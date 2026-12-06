# frozen_string_literal: true

# Which waiting session gets the next worker (docs/design/worker-priorities.md
# §4.3). The drain grants what this returns; the forecast walks the same order
# without granting, so the two cannot disagree.
#
# Companies are served one at a time, the one whose session has waited longest
# first. Inside a company a project below its guarantee is served first, since
# nobody else may use that worker. A shared worker goes to the project ranked
# first by:
#
#   1. a person waiting: its next session is an agent session someone opened;
#   2. overdue: its oldest session has waited longer than the maximum wait;
#   3. its priority, High, Normal, Low (ignored between overdue projects);
#   4. the longest wait: whose oldest session joined the queue first.
#
# The project then starts its own next session: one a person waits on, then
# one moved to top (the latest move first), then one overdue (the oldest
# first), then the rest in the project's queue order (SessionAdmissionKey).
#
# Only where we host. Elsewhere, and for agent logins, which belong to no
# project, the session that joined first goes first, as it always has.
class SessionAdmissionOrder
  PRIORITY_RANK = { "high" => 0, "normal" => 1, "low" => 2 }.freeze

  # @param pools [Array<SessionAdmissionPool>]
  # @param room [Hash{Integer => Integer}] what each pool's own cap still lets
  #   in; spent by #granted!
  # @param budget [SessionAdmissionBudget] the companies' workers; spent by #granted!
  # @param queues [Hash{Integer => Array<SessionAdmission>}] waiting admissions
  #   by pool id: at least the first the pool may start in its order, and its
  #   oldest
  # @param refill [#call, nil] (pool, count) → the pool's waiting admissions read
  #   again, when those loaded run out while it still has room
  def initialize(pools:, queues:, room:, budget:, refill: nil, now: Time.current)
    @pools = pools
    @room = room
    @budget = budget
    @refill = refill
    @now = now
    @ranked = Deployment.saas?
    @max_wait = SessionAdmissionPolicy.max_wait
    @queues = pools.to_h { |pool| [ pool.id, in_project_order(pool, Array(queues[pool.id])) ] }
    @priorities = load_priorities
    @groups = group_by_company
  end

  # The admission to grant next, or nil when no pool may grant one.
  def next_admission
    @groups.each do |pools|
      open = pools.select { |pool| grantable?(pool) }
      next if open.empty?

      guaranteed = open.select { |pool| @budget.guaranteed_room?(pool.key) }
      return head(guaranteed.presence || open).first
    end
    nil
  end

  def granted!(admission)
    pool = take!(admission)
    @room[pool.id] -= 1
    @budget.spend!(pool.key)
  end

  # The admission left the queue without a worker: its run was stopped.
  def dropped!(admission) = take!(admission)

  # What is left once nothing more can be granted, in the order it would start
  # as workers free up: the same ranking, room and budget aside, except that a
  # project still owed guaranteed workers takes the next ones, as the drain
  # would give it whichever worker frees first.
  def remaining
    owed = @pools.to_h { |pool| [ pool.id, @budget.guaranteed_room(pool.key) ] }
    rest = []
    loop do
      waiting = @pools.select { |candidate| @queues[candidate.id].any? }
      pool = head(waiting.select { |candidate| owed[candidate.id].positive? }.presence || waiting).last
      break unless pool

      owed[pool.id] -= 1 if owed[pool.id].positive?
      rest << @queues[pool.id].shift
    end
    rest
  end

  private

  # [the first admission of the best-ranked pool, that pool], or [] for none.
  def head(pools)
    pool = pools.min_by { |candidate| rank(candidate) }
    pool ? [ @queues[pool.id].first, pool ] : []
  end

  def grantable?(pool)
    room = @room.fetch(pool.id, 0)
    return false unless room.positive? && loaded?(pool, room)

    @budget.clamp(room, pool.key).positive?
  end

  def loaded?(pool, room)
    return true if @queues[pool.id].any?
    return false unless @refill

    @queues[pool.id] = in_project_order(pool, Array(@refill.call(pool, room)))
    @queues[pool.id].any?
  end

  def take!(admission)
    pool = @pools.find { |candidate| candidate.id == admission.session_admission_pool_id }
    @queues[pool.id].delete(admission)
    pool
  end

  def ranked?(pool) = @ranked && !@budget.project_id_for(pool.key).nil?

  def overdue?(admission) = @now - admission.created_at > @max_wait

  def rank(pool)
    queue = @queues[pool.id]
    oldest = queue.min_by(&:id)
    return [ 1, 1, 1, oldest.id ] unless ranked?(pool)

    overdue = overdue?(oldest)
    [
      queue.first.queue_class == SessionAdmissionKey::PERSON_WAITING ? 0 : 1,
      overdue ? 0 : 1,
      overdue ? 0 : PRIORITY_RANK.fetch(@priorities[@budget.project_id_for(pool.key)].to_s, 1),
      oldest.id
    ]
  end

  def in_project_order(pool, queue)
    return queue.sort_by(&:id) unless ranked?(pool)

    queue.sort_by do |admission|
      overdue = admission.queue_class == SessionAdmissionKey::ORDINARY && overdue?(admission)
      next [ admission.queue_class, 0, 0, 0, admission.id ] if overdue

      [ admission.queue_class, 1, admission.order_bucket, admission.order_key, admission.id ]
    end
  end

  def load_priorities
    return {} unless @ranked

    ids = @pools.filter_map { |pool| @budget.project_id_for(pool.key) }
    ids.empty? ? {} : Project.where(id: ids).pluck(:id, :worker_priority).to_h
  end

  # A pool outside a company (an agent login's) is a group of its own.
  def group_by_company
    groups = @pools.group_by { |pool| @budget.company_id_for(pool.key) || "pool:#{pool.id}" }.values
    groups.sort_by { |pools| pools.filter_map { |pool| @queues[pool.id].map(&:id).min }.min || Float::INFINITY }
  end
end
