# frozen_string_literal: true

class SessionConcurrencyLimit < ApplicationRecord
  include TenantColumns

  # A Company row is what the installation sells and bills for. A Project row
  # carries up to two numbers: `max_sessions` caps the project and takes nothing
  # from the company; `guaranteed_sessions` keeps workers for it out of the
  # company's limit (docs/design/worker-priorities.md §4.1).
  SCOPE_TYPES = %w[Project Company].freeze

  validates :scope_type, inclusion: { in: SCOPE_TYPES }
  validates :max_sessions, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :max_sessions, presence: true, if: :company_scope?
  validates :guaranteed_sessions, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validates :guaranteed_sessions, absence: true, if: :company_scope?
  validate :project_row_sets_a_number
  validate :guarantee_within_max
  validates :scope_id, uniqueness: { scope: :scope_type }
  validate :scope_must_exist
  validate :fits_within_company_limit
  # On change only: a company given fewer before the minimum existed keeps them
  # until its number is changed.
  validate :company_has_minimum_workers, if: -> { company_scope? && will_save_change_to_max_sessions? }
  validate :trial_company_runs_one_worker, if: -> { company_scope? && will_save_change_to_max_sessions? }

  # Here rather than in a caller: three places write these rows, and a raised cap
  # has to reach the pools now rather than at the next reconciliation.
  after_commit :publish_change
  after_commit :record_capacity_change, if: :company_scope?
  before_destroy :refuse_to_unbound_a_metered_company, if: :company_scope?

  scope :for_projects, -> { where(scope_type: "Project") }
  scope :for_companies, -> { where(scope_type: "Company") }
  scope :guaranteeing, -> { for_projects.where.not(guaranteed_sessions: nil) }

  # For a project, one number given alone is a reservation of it: a cap and a
  # guarantee at once, which is what a project limit meant before the split and
  # still means outside SaaS.
  def self.set!(scope:, max_sessions:, guaranteed_sessions: :same)
    row = find_or_initialize_by(scope_type: scope.class.base_class.name, scope_id: scope.id)
    attributes = { max_sessions: max_sessions }
    if row.project_scope?
      attributes[:guaranteed_sessions] = guaranteed_sessions == :same ? max_sessions : guaranteed_sessions
    end
    row.update!(attributes)
  end

  # Nil means unbounded AND unbilled — how an internal organisation is exempted
  # without a special case. A Marketplace deployment must forbid it, because
  # "unlimited" has no encoding in a metering record.
  def self.for_company(company_id)
    return nil if company_id.blank?

    find_by(scope_type: "Company", scope_id: company_id)&.max_sessions
  end

  # Lowering a company below its own reservations is allowed (see
  # #fits_within_company_limit); the drain then pauses them
  # (SessionAdmissionBudget). The admin's Session admission page lists these.
  def self.overcommitted_companies
    limits = for_companies.pluck(:scope_id, :max_sessions).to_h
    return [] if limits.empty?

    reservations = guaranteeing.pluck(:scope_id, :guaranteed_sessions).to_h
    return [] if reservations.empty?

    companies = Project.where(id: reservations.keys).pluck(:id, :company_id).to_h
    totals = Hash.new(0)
    reservations.each { |project_id, max| (cid = companies[project_id]) && totals[cid] += max }

    limits.filter_map do |company_id, limit|
      reserved = totals[company_id]
      next if reserved <= limit

      { company_id: company_id, limit: limit, reserved: reserved }
    end
  end

  def self.below_minimum_workers = "must be at least #{Deployment.minimum_workers} in an AWS Marketplace installation"

  def scope_record
    scope_type&.safe_constantize&.find_by(id: scope_id)
  end

  # The screens need the same arithmetic the validation uses, so both ask this.
  def allocation
    SessionConcurrencyAllocation.new(company_id: company_id, excluding: id)
  end

  def project_scope? = scope_type == "Project"

  private

  # In the model rather than a controller because three places write these rows.
  # Only a guarantee takes workers out of the company; a cap takes none.
  #
  # A company row is deliberately not validated upward: nothing above it is a
  # budget, and a downgrade of what a customer pays for must not be blocked by
  # how they happened to divide it among projects.
  def fits_within_company_limit
    return unless project_scope?
    return if guaranteed_sessions.blank?

    budget = allocation
    return if budget.fits?(guaranteed_sessions)

    errors.add(:guaranteed_sessions, budget.refusal_for(guaranteed_sessions))
  end

  def project_row_sets_a_number
    return unless project_scope?
    return if max_sessions.present? || guaranteed_sessions.present?

    errors.add(:base, "A project's limit needs a guaranteed number, a maximum, or both")
  end

  def guarantee_within_max
    return if max_sessions.blank? || guaranteed_sessions.blank?
    return if guaranteed_sessions.to_i <= max_sessions.to_i

    errors.add(:guaranteed_sessions, "can't be more than the maximum of #{max_sessions}")
  end

  def company_has_minimum_workers
    return if errors.include?(:max_sessions) || max_sessions >= Deployment.minimum_workers

    errors.add(:max_sessions, self.class.below_minimum_workers)
  end

  def trial_company_runs_one_worker
    return if max_sessions == Billing::Trial::WORKERS
    return unless scope_record && Billing::Trial.workers_fixed?(scope_record)

    errors.add(:max_sessions, Company::TRIAL_RUNS_ONE_WORKER)
  end

  def scope_must_exist
    return if scope_type.blank? || scope_id.blank?
    return if scope_record

    errors.add(:scope_id, "has no matching #{scope_type}")
  end

  def publish_change
    SessionAdmissionService.transaction { |policy| policy.update!(revision: policy.revision + 1) }
    SessionAdmissionService.drain!
  end

  def company_scope? = scope_type == "Company"

  # Every path that clears a limit lands here — the company's own settings page,
  # the admin form, the console — so the rule lives here rather than in each.
  def refuse_to_unbound_a_metered_company
    payer = Billing::Payer.for(scope_record)

    if payer.requires_bound?
      errors.add(:base, "This installation meters its capacity to AWS Marketplace, so a company cannot be left unlimited")
    elsif payer.bills?
      errors.add(:base, "A company that pays cannot be left unlimited; only a company managed by Aixle runs without a limit")
    else
      return
    end
    throw :abort
  end

  # The metered quantity is the peak the installation offered during the hour,
  # which an hourly sample of the live rows cannot see. Recording the change
  # itself is what makes a limit raised for ten minutes billable.
  #
  # Skipped when the company is already gone: the row is an orphan of a destroyed
  # company (nothing cascades these), and the log's foreign key would refuse it.
  def record_capacity_change
    return unless Company.exists?(id: scope_id)

    CompanyCapacityChange.record!(company_id: scope_id, max_sessions: destroyed? ? nil : max_sessions)
  end
end
