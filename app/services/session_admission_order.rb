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
#   2. overdue: its next session has waited longer than the maximum wait;
#   3. its priority, High, Normal, Low (ignored between overdue projects);
#   4. the longest wait: whose next session joined the queue first.
#
# Only where we host. Elsewhere, and for agent logins, which belong to no
# project, the session that joined first goes first, as it always has.
#
# A project serves its own sessions in the order they joined. Each queue holds
# a pool's waiting admissions head first, loaded with the session's type
# (SessionAdmission.with_session_type).
class SessionAdmissionOrder
  PRIORITY_RANK = { "high" => 0, "normal" => 1, "low" => 2 }.freeze

  # @param pools [Array<SessionAdmissionPool>]
  # @param queues [Hash{Integer => Array<SessionAdmission>}] by pool id
  # @param room [Hash{Integer => Integer}] what each pool's own cap still lets
  #   in; spent by #granted!
  # @param budget [SessionAdmissionBudget] the companies' workers; spent by #granted!
  # @param refill [#call, nil] (pool, after_id, count) → the pool's next waiting
  #   admissions, when its loaded queue runs out while it still has room
  def initialize(pools:, queues:, room:, budget:, refill: nil, now: Time.current)
    @pools = pools
    @queues = pools.to_h { |pool| [ pool.id, Array(queues[pool.id]).dup ] }
    @room = room
    @budget = budget
    @refill = refill
    @now = now
    @ranked = Deployment.saas?
    @max_wait = SessionAdmissionPolicy.max_wait
    @last_id = {}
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
  # as workers free up: the same ranking, room and budget aside.
  def remaining
    rest = []
    while (pool = head(@pools.select { |candidate| @queues[candidate.id].any? }).last)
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

    @queues[pool.id] = @refill.call(pool, @last_id.fetch(pool.id, 0), room).to_a
    @queues[pool.id].any?
  end

  def take!(admission)
    pool = @pools.find { |candidate| candidate.id == admission.session_admission_pool_id }
    @queues[pool.id].delete(admission)
    @last_id[pool.id] = [ @last_id.fetch(pool.id, 0), admission.id ].max
    pool
  end

  def rank(pool)
    head = @queues[pool.id].first
    project_id = @budget.project_id_for(pool.key)
    return [ 1, 1, 1, head.id ] unless @ranked && project_id

    overdue = @now - head.created_at > @max_wait
    [
      head[:session_type] == "agent_session" ? 0 : 1,
      overdue ? 0 : 1,
      overdue ? 0 : PRIORITY_RANK.fetch(@priorities[project_id].to_s, 1),
      head.id
    ]
  end

  def load_priorities
    return {} unless @ranked

    ids = @pools.filter_map { |pool| @budget.project_id_for(pool.key) }
    ids.empty? ? {} : Project.where(id: ids).pluck(:id, :worker_priority).to_h
  end

  # A pool outside a company (an agent login's) is a group of its own.
  def group_by_company
    groups = @pools.group_by { |pool| @budget.company_id_for(pool.key) || "pool:#{pool.id}" }.values
    groups.sort_by { |pools| pools.filter_map { |pool| @queues[pool.id].first&.id }.min || Float::INFINITY }
  end
end
