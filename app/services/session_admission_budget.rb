# frozen_string_literal: true

# The drain's per-pass arithmetic. Two tiers bound a grant: the pool's own cap,
# and the company's limit, where an absent company limit means unbounded.
#
# A project's guarantee is a floor: that many workers are kept for it, and idle
# ones are never lent, because lending them to whoever asked first is the one
# thing a guarantee promises it will not do. Above its guarantee a project
# competes for what the guarantees leave, like a project without one, up to its
# own cap (docs/design/worker-priorities.md §6.4).
#
# A company whose guarantees add up to more than it may run (lowered after they
# were saved, a trial, a spent allowance) honours none of them: every project
# shares the limit. Honouring them would leave every project without one with
# nothing at all.
#
# Built once per pass inside the writer lock. Every headroom handed out must be
# returned through #spend!, or two pools drained in the same pass are each told
# the whole remainder is free.
class SessionAdmissionBudget
  POOL_KEY = /\Aproject:(\d+)\z/

  # @param pool_keys [Array<String>] the pools this pass will visit, so their
  #   companies resolve in one query rather than one per pool
  # @param occupied [ActiveRecord::Relation] the admissions that count as
  #   holding a slot
  def initialize(pool_keys = [], occupied: SessionAdmission.occupied)
    @guarantees = SessionConcurrencyLimit.guaranteeing.pluck(:scope_id, :guaranteed_sessions).to_h
    # Not the configured limit but the one the company may actually use: where we
    # host, a free allowance caps it and spending the allowance ends it. The meter
    # reads the same number, so nobody is billed for a slot the drain refuses.
    @company_limits = Billing::EffectiveCapacity.for_companies
    @occupied = occupied.joins(:session_admission_pool)
                        .group("session_admission_pools.key").count
                        .each_with_object(Hash.new(0)) { |(key, count), by_project| (id = project_id_for(key)) && by_project[id] += count }
    @project_company = resolve_companies(pool_keys)

    @company_headroom = {}
    @shared_headroom = {}
    @paused_companies = Set.new
    @company_limits.each_key { |company_id| compute_company_headroom(company_id) }
  end

  # A nil headroom means that tier does not bound this pool at all.
  def clamp(available, pool_key)
    project_id = project_id_for(pool_key)
    company_id = project_id && @project_company[project_id]
    company = @company_headroom[company_id]
    return [ available, 0 ].max if company.nil?

    room = own_headroom(project_id) + @shared_headroom[company_id]
    [ [ available, room, company ].min, 0 ].max
  end

  # Whether every worker the company may run is busy. False for a company with
  # no limit, which is never full.
  def company_full?(pool_key)
    project_id = project_id_for(pool_key)
    company = @company_headroom[project_id && @project_company[project_id]]
    !company.nil? && company <= 0
  end

  # How many guaranteed workers the project still has free, ones nobody else
  # may use.
  def guaranteed_room(pool_key)
    project_id = project_id_for(pool_key)
    return 0 if project_id.nil? || @company_headroom[@project_company[project_id]].nil?

    own_headroom(project_id)
  end

  def guaranteed_room?(pool_key) = guaranteed_room(pool_key).positive?

  def company_id_for(pool_key)
    project_id = project_id_for(pool_key)
    project_id && @project_company[project_id]
  end

  def project_id_for(pool_key)
    match = POOL_KEY.match(pool_key.to_s)
    match && match[1].to_i
  end

  def spend!(pool_key)
    project_id = project_id_for(pool_key)
    company_id = project_id && @project_company[project_id]
    return if company_id.nil? || @company_headroom[company_id].nil?

    @shared_headroom[company_id] -= 1 unless own_headroom(project_id).positive?
    @occupied[project_id] += 1
    @company_headroom[company_id] -= 1
  end

  private

  def guarantee(project_id)
    return 0 if @paused_companies.include?(@project_company[project_id])

    @guarantees.fetch(project_id, 0)
  end

  def own_headroom(project_id) = [ guarantee(project_id) - @occupied[project_id], 0 ].max

  def resolve_companies(pool_keys)
    ids = @guarantees.keys.to_set
    @occupied.each_key { |id| ids << id }
    pool_keys.each { |key| (id = project_id_for(key)) && (ids << id) }
    return {} if ids.empty?

    Project.where(id: ids.to_a).pluck(:id, :company_id).to_h
  end

  # A company with no limit row gets no entry, and a missing entry is what
  # "unbounded" means everywhere else in this class.
  def compute_company_headroom(company_id)
    limit = @company_limits[company_id]
    project_ids = @project_company.select { |_, cid| cid == company_id }.keys
    guaranteed_total = project_ids.sum { |id| @guarantees.fetch(id, 0) }

    if SessionConcurrencyAllocation.paused?(limit: limit, reserved: guaranteed_total)
      @paused_companies << company_id
      guaranteed_total = 0
    end

    occupied = project_ids.sum { |id| @occupied[id] }
    above_guarantees = project_ids.sum { |id| [ @occupied[id] - guarantee(id), 0 ].max }

    @company_headroom[company_id] = [ limit - occupied, 0 ].max
    @shared_headroom[company_id] = [ limit - guaranteed_total - above_guarantees, 0 ].max
  end
end
