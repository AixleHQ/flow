# frozen_string_literal: true

# A machine pool that agent sessions can run on instead of the hosted runtime
# (docs/design/agent-runtimes/DESIGN.md §2.1). A null project makes it a company
# runner, visible to every project of the company.
class Runner < ApplicationRecord
  extend Enumerize
  include RunnerStateMachine

  # §2.7, §7.1. `reuse`: a scrub after every session. `reset`: a reset after
  # every session, on the same machine. `fresh`: a new machine or workspace per
  # session. Which a type takes, and the default, are data of the type
  # (Runners::Infrastructure::ConfigSchema.record_rules).
  enumerize :runner_type, in: %i[manual coder kubernetes], predicates: true
  enumerize :reuse_policy, in: %i[reuse reset fresh], predicates: true
  # The policies under which the workspace outlives the session.
  WARM_POLICIES = %w[reuse reset].freeze

  belongs_to :company
  belongs_to :project, optional: true
  belongs_to :integration, optional: true
  # Null only once its creator has been permanently deleted.
  belongs_to :created_by, class_name: "User", optional: true

  # A runner leaves only with its project or company (its own delete is soft,
  # §2.5), and the project's runners go before its workflows and runs, so the
  # references are cleared here rather than blocking that delete.
  has_many :workflows, dependent: :nullify
  has_many :workflow_runs, dependent: :nullify
  has_many :steps, dependent: :nullify
  has_many :step_runs, dependent: :nullify
  has_many :terminal_sessions, dependent: :nullify
  # Removed with the runner by their foreign keys' ON DELETE CASCADE.
  has_many :environments, class_name: "RunnerEnvironment", inverse_of: :runner
  has_many :credentials, class_name: "RunnerCredential", inverse_of: :runner

  before_validation :default_reuse_policy

  validates :created_by, presence: true, on: :create
  validates :name, presence: true
  validates :runner_type, presence: true
  validates :reuse_policy, presence: true
  validates :max_concurrency, presence: true, numericality: { only_integer: true, greater_than: 0 }
  validates :max_environments, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validate :matches_type_rules, if: -> { type_rules }
  validate :name_unique_in_scope, if: -> { name.present? && company_id.present? && deleted_at.nil? }
  validate :project_belongs_to_same_company, if: -> { project_id.present? }
  validate :integration_usable, if: -> { type_rules&.integration && integration.present? }
  # The integration is chosen when the runner is created: its environments and
  # their holds belong to it (runner-coder.md §7.1). To use another one, create a new runner.
  validate :integration_unchanged, on: :update
  # Only when config or the type changes: a stored config that a later, tighter
  # schema refuses must not block its runner's revoke or delete, which save
  # with whiny_persistence.
  validate :config_matches_schema, if: -> { runner_type.present? && (new_record? || config_or_type_changing?) }

  scope :not_deleted, -> { where(deleted_at: nil) }
  scope :deleted, -> { where.not(deleted_at: nil) }
  # The company's own runners, visible to every project: not a project's.
  scope :company_level, -> { where(project_id: nil) }
  # Not disabled, revoked or deleted: the runners whose health is checked
  # (Runners::Interface.check_health!).
  scope :live, -> { not_deleted.where(status: RunnerStateMachine::HEALTH_STATES.map(&:to_s)) }
  # Neither revoked nor deleted: the runners a machine may still talk to.
  # `retired?` is the same question for one record.
  scope :not_retired, -> { not_deleted.where.not(status: "revoked") }
  # Revoked or deleted: `retired?` for a query.
  scope :retired, -> { where(status: "revoked").or(where.not(deleted_at: nil)) }
  # Never seen, or last seen before `time`.
  scope :not_seen_since, ->(time) { where(last_seen_at: nil).or(where(arel_table[:last_seen_at].lt(time))) }
  # What a picker offers: the company's runners and the project's own, live
  # ones only. What a reference may name, deleted ones included, is
  # TenantScope.owned(Runner, project:).
  scope :visible_for_project, ->(project) {
    where(company_id: project.company_id, project_id: nil).or(where(project_id: project.id)).not_deleted
  }

  # The same questions for a raw `reuse_policy` value, where there is no record at hand
  # (a plucked column). The record predicates call them.
  def self.warm_policy?(policy) = WARM_POLICIES.include?(policy.to_s)

  def self.reuse_policy?(policy) = policy.to_s == "reuse"

  # The runner's `reuse_policy` as it is stored now, with no record loaded and no cache:
  # a release reads it at the moment it decides.
  def self.reuse_policy_of(id) = where(id: id).pick(:reuse_policy)

  # Not disabled, revoked or deleted: the record form of `scope :live`, the runners whose
  # health is checked.
  def live?
    deleted_at.nil? && status.to_sym.in?(RunnerStateMachine::HEALTH_STATES)
  end

  # The workspace outlives the session: `reuse` or `reset`, as against `fresh`.
  def warm?
    self.class.warm_policy?(reuse_policy)
  end

  # Who runs the machines a session's credential goes to (§3.2, §11).
  def operated_by
    project ? "#{company.name}/#{project.name}" : company.name
  end

  # The agent CLI runs on the workspace's machine, not in a session container
  # (docs/design/agent-runtimes/runner-host-mode.md). The mode is fixed when the runner is created.
  def host_mode?
    Runners::Infrastructure::ConfigSchema.value(config, "execution_mode") == "host"
  end

  # The platform makes this runner's environments (`coder`), as against a `manual` runner's
  # machines, which an operator registers: the runner page lists Environments, not Machines.
  def provisioned?
    capabilities.to_h["provisionable"] == true
  end

  # How many environments of the runner may exist at once (not counting `gone` ones):
  # `max_environments`, or `max_concurrency` when that is not set.
  def environment_limit
    max_environments || max_concurrency
  end

  # The integration's health answer the adapter keeps for a while (`health["checked_at"]`
  # and `result`), written without a lock and without callbacks: it is a cache of one
  # column that nothing else reads for a decision, and a lost write is made again by the
  # next check.
  def record_health!(outcome)
    update_columns(health: outcome)
  end

  # Clears the reference when the integration is removed (docs/design/agent-runtimes/runner-coder.md
  # §12). Only a deleted runner: its row stays for its sessions' history, and a runner that
  # is not deleted keeps its integration.
  def release_integration!
    raise ArgumentError, "runner #{id} is not deleted" if deleted_at.nil?

    update!(integration: nil)
  end

  private

  def type_rules
    Runners::Infrastructure::ConfigSchema.record_rules(runner_type)
  end

  def default_reuse_policy
    self.reuse_policy ||= type_rules&.default_reuse_policy
  end

  # The type's rules for the runner's own columns (ConfigSchema.record_rules): the
  # values of `reuse_policy`, and whether `max_environments` and an `integration` are
  # there. Data, so no type is named here.
  def matches_type_rules
    rules = type_rules
    unless rules.reuse_policies.include?(reuse_policy)
      errors.add(:reuse_policy, "must be #{rules.reuse_policies.join(' or ')} on a #{runner_type} runner")
    end
    errors.add(:max_environments, :present) if max_environments && !rules.max_environments
    if rules.integration
      # A deleted runner's integration may be removed: the runner row is kept for its sessions' history.
      errors.add(:integration, :blank) if integration.blank? && deleted_at.nil?
    elsif integration.present?
      errors.add(:integration, :present)
    end
  end

  # The unique index compares lower(name) within (company, project or none),
  # among rows that are not deleted.
  def name_unique_in_scope
    taken = Runner.not_deleted.where(company_id: company_id, project_id: project_id)
                  .where("lower(name) = ?", name.downcase)
    taken = taken.where.not(id: id) if persisted?
    errors.add(:name, :taken) if taken.exists?
  end

  def project_belongs_to_same_company
    return if project.blank? || company.blank?
    return if project.company_id == company_id

    errors.add(:project, "must belong to the same company")
  end

  # §2.6: a company runner may use only a company-wide Coder integration; a
  # project runner, a company-wide one or one of its own project's.
  def integration_usable
    return errors.add(:integration, "must be a Coder integration") unless integration.coder?
    return errors.add(:integration, "must belong to the same company") if integration.company_id != company_id
    return if integration.project_id.nil? || integration.project_id == project_id

    errors.add(:integration, project_id ? "must be company-wide or this project's" : "must be company-wide")
  end

  # The one change allowed is the removal of the integration from a deleted runner
  # (`release_integration!`).
  def integration_unchanged
    return unless will_save_change_to_integration_id?
    return if deleted_at.present? && integration_id.nil?

    errors.add(:integration, "cannot be changed after the runner is created")
  end

  def config_or_type_changing?
    will_save_change_to_config? || will_save_change_to_runner_type?
  end

  # The schema and the type's rules (Runners::Infrastructure::ConfigSchema), pure checks of
  # the config hash: a model validation does no IO and calls no service.
  def config_matches_schema
    Runners::Infrastructure::ConfigSchema.errors(config, runner_type).each { |message| errors.add(:config, message) }
  end
end
