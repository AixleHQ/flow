# frozen_string_literal: true

# A company's limit read as a budget its project limits are drawn from, and the
# one place that turns a refusal into a sentence somebody can act on.
#
# The budget used to be a deployment-wide ceiling, which made every company's
# headroom depend on what other companies had spent — unusable for an
# installation running several organisations, and not the number a customer is
# sold. A company with no limit of its own is unbounded, and unbilled.
#
# Only guarantees are counted: a project's maximum takes nothing from the
# company. Charging every project its default
# instead would be arithmetically honest and leave the feature unusable: sixteen
# projects on a default of four would need a company limit of sixty-four before
# the first save was allowed.
class SessionConcurrencyAllocation
  # @param company_id [Integer, nil] nil — an orphaned project — refuses nothing
  # @param excluding [Integer, nil] the row being changed, so its own current
  #   value is not counted against the change
  def initialize(company_id:, excluding: nil)
    @company_id = company_id
    @excluding = excluding
  end

  # Reservations that add up to more than the company may run are not honoured
  # at all (SessionAdmissionBudget). The drain and the screens both ask this.
  def self.paused?(limit:, reserved:) = !limit.nil? && reserved > limit

  attr_reader :company_id

  def company_limit = SessionConcurrencyLimit.for_company(company_id)

  # What the company may actually run: its limit under a trial or a spent
  # allowance. Nil means unbounded.
  def effective_limit = Billing::EffectiveCapacity.for_company(company_id)

  # Every project's reservation, the row being changed included.
  def reserved_by_all = project_rows.sum(:guaranteed_sessions)

  def paused? = self.class.paused?(limit: effective_limit, reserved: reserved_by_all)

  def rows
    @rows ||= load_rows
  end

  def allocated = rows.sum(&:guaranteed_sessions)

  # Nil means there is no budget to fit inside.
  def available
    cap = company_limit
    return nil if cap.nil?

    [ cap - allocated, 0 ].max
  end

  def fits?(guaranteed_sessions)
    headroom = available
    headroom.nil? || guaranteed_sessions.to_i <= headroom
  end

  # Every row belongs to the company doing the asking, so unlike the
  # deployment-wide budget this replaced, there is nothing to anonymise but a
  # project hidden from `viewer`, named for its owner.
  def breakdown(viewer:)
    names = Project.names_for(rows.map(&:scope_record).grep(Project), viewer)
    rows.map do |row|
      {
        name: names[row.scope_id] || row.scope_record&.name || "Project ##{row.scope_id}",
        guaranteed_sessions: row.guaranteed_sessions,
        max_sessions: row.max_sessions
      }
    end
  end

  def refusal_for(guaranteed_sessions)
    cap = company_limit
    kept = Deployment.saas? ? "guaranteed to" : "reserved by"

    "#{guaranteed_sessions} exceeds the company's #{cap} workers. " \
      "#{allocated} of #{cap} is already #{kept} other projects, " \
      "so this project can be set to at most #{available}."
  end

  private

  def load_rows
    return [] if company_id.blank?

    scope = project_rows
    scope = scope.where.not(id: @excluding) if @excluding
    scope.order(:scope_id).to_a
  end

  def project_rows
    return SessionConcurrencyLimit.none if company_id.blank?

    SessionConcurrencyLimit.guaranteeing.where(scope_id: Project.where(company_id: company_id).select(:id))
  end
end
