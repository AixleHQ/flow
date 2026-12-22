# frozen_string_literal: true

class Project < ApplicationRecord
  include AnalyticsTracked

  after_create_commit do
    report_analytics("project_created") do
      { is_first: Analytics.first_for_company?(Project.where(company_id: company_id), self),
        from_template: Current.analytics_origin == "template" }
    end
  end

  extend Enumerize

  # Constants
  ARTIFACTS_LANGUAGES = %w[en ru es zh fr de ja pt it pl uk].freeze

  enumerize :state, in: %i[active paused archived], default: :active, predicates: true, scope: true
  # Which project of its company gets a shared worker first, where we host
  # (SessionAdmissionOrder). Elsewhere every project stays Normal.
  enumerize :worker_priority, in: %i[high normal low], default: :normal
  # Which of its waiting sessions gets the next worker the project receives
  # (SessionAdmissionKey). The column defaults to arrival for the projects that
  # existed before; a project created where we host starts with oldest work.
  attribute :queue_order, :string, default: -> { Deployment.saas? ? "oldest_work" : "arrival" }
  enumerize :queue_order, in: %i[oldest_work furthest_along task_priority arrival]
  # Who reaches the project besides its owner and members (docs/design/project-visibility.md).
  # Each level shuts out more than the one before it.
  VISIBILITIES = %w[company_admins company_owners private].freeze
  HIDING_VISIBILITIES = %w[company_owners private].freeze
  enumerize :visibility, in: VISIBILITIES, default: "company_admins", predicates: { prefix: true }, scope: true

  # Associations
  belongs_to :company
  belongs_to :owner, class_name: "User", inverse_of: :owned_projects
  has_many :project_collaborators, dependent: :destroy
  has_many :collaborators, through: :project_collaborators, source: :user
  has_many :project_favorites, dependent: :destroy
  has_many :feature_flag_project_overrides, dependent: :delete_all
  has_many :project_teams, -> { order(:name) }, inverse_of: :project, dependent: :destroy
  has_many :favorited_by_users, through: :project_favorites, source: :user
  has_many :terminal_sessions, dependent: :nullify
  has_many :oauth_credentials, as: :owner, dependent: :destroy
  has_many :config_items, as: :scope, dependent: :destroy
  has_many :agents, as: :scope, dependent: :destroy
  has_many :tools, as: :scope, dependent: :destroy
  has_many :mcp_servers, as: :scope, dependent: :destroy, class_name: "MCPServer"
  has_many :skills, as: :scope, dependent: :destroy
  has_many :assets, as: :scope, dependent: :destroy
  has_many :folders, as: :scope, dependent: :destroy
  has_many :repositories, as: :scope, dependent: :destroy
  # Before :integrations — a Coder runner's integration refuses to go while the runner uses it.
  has_many :runners, dependent: :destroy
  has_many :integrations, dependent: :destroy
  has_many :project_trackers, dependent: :destroy
  has_many :email_inboxes, dependent: :destroy
  # Tasks, then columns, then boards, all before workflows: tasks restrict their
  # column, Workflow#check_column_bindings aborts while ColumnWorkflowBindings
  # exist, and column_transitions.workflow_run_id is RESTRICT.
  has_many :board_activities, dependent: :delete_all
  has_many :board_tasks, dependent: :destroy
  has_many :board_columns, dependent: :destroy
  has_many :boards, -> { in_order }, dependent: :destroy, inverse_of: :project
  has_many :board_column_placements, dependent: :delete_all
  has_many :board_fields, -> { order(:position, :id) }, dependent: :delete_all, inverse_of: :project
  has_many :board_view_presets, dependent: :destroy
  has_many :workflows, as: :scope, dependent: :destroy
  has_many :workflow_runs, dependent: :destroy
  has_many :task_budget_defaults, dependent: :destroy
  # A limit outliving its project kept reserving capacity nobody could use.
  has_one :session_concurrency_limit, as: :scope, dependent: :destroy
  has_many :template_installs, dependent: :destroy
  has_many :insights_otlp_batches, dependent: :delete_all

  # Validations
  validates :name, presence: true, uniqueness: { scope: :company_id }
  validates :slug, presence: true,
                   uniqueness: { scope: :company_id },
                   format: { with: /\A[a-z0-9-]+\z/, message: "only allows lowercase letters, numbers, and hyphens" }
  validates :preferred_artifacts_language, inclusion: { in: ARTIFACTS_LANGUAGES }, allow_nil: false
  validate :owner_belongs_to_company
  validate :private_has_no_collaborators, if: :visibility_private?

  # Callbacks
  before_validation :generate_slug, on: :create
  # Prepended so it runs before :terminal_sessions' nullify, after which nothing finds them.
  before_destroy :mark_sessions_for_purge, prepend: true
  after_destroy_commit :cancel_active_sessions
  after_update_commit -> { SessionAdmissionKey.recompute!(self) }, if: :saved_change_to_queue_order?
  after_update_commit -> { ProjectVisibilityChange.new(self, actor: Current.analytics_actor).apply! },
                      if: :saved_change_to_visibility?

  # Scopes
  scope :with_computed_counts, -> {
    select(
      "projects.*",
      "(SELECT COUNT(*) FROM terminal_sessions WHERE terminal_sessions.project_id = projects.id) AS cached_sessions_count",
      "(SELECT MAX(terminal_sessions.started_at) FROM terminal_sessions WHERE terminal_sessions.project_id = projects.id) AS cached_last_activity_at",
      "(SELECT COUNT(*) FROM workflows WHERE workflows.scope_id = projects.id AND workflows.scope_type = 'Project' AND workflows.deleted_at IS NULL AND workflows.draft_of_id IS NULL) AS cached_workflows_count",
      "(SELECT COUNT(*) FROM board_tasks WHERE board_tasks.project_id = projects.id) AS cached_board_tasks_count",
      "(SELECT COUNT(*) FROM project_collaborators WHERE project_collaborators.project_id = projects.id) AS cached_collaborators_count"
    )
  }
  scope :for_company, ->(company) { where(company: company) }
  # Favorites-first ordering for ONE user, as an ORDER BY prefix: chain the
  # list's own ordering after it (`favorites_first_for(user).order(:name)`) so
  # the existing order still decides everything within each group.
  #
  # A subquery rather than a join: joining project_favorites would either drop
  # the non-favorites (INNER) or need a user-filtered LEFT JOIN condition, and
  # both fight with the `select` that with_computed_counts already builds.
  scope :favorites_first_for, ->(user) {
    favorite_project_ids = ProjectFavorite.where(user_id: user&.id).select(:project_id)

    order(Arel.sql("CASE WHEN projects.id IN (#{favorite_project_ids.to_sql}) THEN 0 ELSE 1 END"))
  }
  scope :for_user, ->(user) {
    member_company_ids = user.company_memberships.active.select(:company_id)
    admin_company_ids = user.company_memberships.active.administering.select(:company_id)
    owner_company_ids = user.company_memberships.active.owners.select(:company_id)

    # Owner/collaborator access requires an ACTIVE membership in the project's
    # company — a user revoked from a company loses its projects even if they
    # still own rows there. (Super admins don't use this scope — /admin only.)
    # Keep in step with #opened_by_role?.
    where(company_id: admin_company_ids, visibility: "company_admins")
      .or(where(company_id: owner_company_ids, visibility: "company_owners"))
      .or(where(owner: user).where(company_id: member_company_ids))
      .or(where(id: user.collaborated_projects.select(:id)).where(company_id: member_company_ids))
  }

  # The projects whose visibility keeps `user` out, in any company. A project open to
  # company admins is not among them even when `user` cannot open it: company-wide
  # lists (Sessions, a member's page) show those as they always have.
  scope :hidden_from, ->(user) {
    hiding = where(visibility: HIDING_VISIBILITIES)
    user ? hiding.where.not(id: for_user(user).select(:id)) : hiding
  }

  # The projects of one company a person can reach.
  scope :for_user_in_company, ->(user, company) { for_user(user).where(company: company) }

  # Ransack
  def self.ransackable_attributes(_auth_object = nil)
    %w[name description state created_at updated_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[company owner]
  end

  # Add a user as collaborator (idempotent)
  def add_collaborator(user)
    project_collaborators.find_or_create_by!(user: user)
  end

  # Remove a user from project
  def remove_collaborator(user)
    project_collaborators.find_by(user: user)&.destroy
  end

  # Check if user has access to project (owner, collaborator, or company admin).
  # ALL branches require an active membership in the project's company: being
  # revoked from the company removes access even for owners/collaborators.
  # Deliberately a LIVE query, not User#active_memberships: that list is
  # memoized per User instance, so a revocation followed by an access check on
  # the same object would answer from the stale list and still grant access.
  # This is a security predicate — it must see the current state.
  # One find_by (not the two exists? calls it replaces) covers both the
  # membership requirement and the company-admin branch.
  def accessible_by?(user)
    return false unless user

    membership = user.company_memberships.usable.find_by(company_id: company_id)
    return false unless membership

    owner_id == user.id ||
      opened_by_role?(membership) ||
      project_collaborators.exists?(user: user)
  end

  # The ids among `user_ids` that #accessible_by? would let in, in two queries
  # for any number of users.
  def accessible_user_ids(user_ids)
    collaborator_ids = project_collaborators.where(user_id: user_ids).pluck(:user_id).to_set
    CompanyMembership.usable.where(company_id: company_id, user_id: user_ids)
                     .select { |membership| owner_id == membership.user_id || opened_by_role?(membership) || collaborator_ids.include?(membership.user_id) }
                     .map(&:user_id).to_set
  end

  # Whether a company role alone, without being on the project, opens it. Keep in
  # step with the scope .for_user.
  def opened_by_role?(membership)
    case visibility.to_s
    when "company_admins" then membership.admin?
    when "company_owners" then membership.owner?
    else false
    end
  end

  def hidden_from?(user)
    HIDING_VISIBILITIES.include?(visibility.to_s) && !(user && accessible_by?(user))
  end

  # What a company-wide list calls the project for `user`: a project hidden from them
  # is named for its owner, never by its own name.
  def name_for(user)
    hidden_from?(user) ? hidden_name : name
  end

  # #name_for over a whole list, `{ id => name }`, loading owners only for the
  # projects hidden from `user`.
  def self.names_for(projects, user)
    hidden_ids = hidden_from(user).where(id: projects.map(&:id)).pluck(:id).to_set
    hidden = projects.select { |project| hidden_ids.include?(project.id) }
    ActiveRecord::Associations::Preloader.new(records: hidden, associations: :owner).call
    projects.to_h { |project| [ project.id, hidden_ids.include?(project.id) ? project.hidden_name : project.name ] }
  end

  def hidden_name
    "Private project · #{owner&.name}"
  end

  # Check if user is admin of project (owner only)
  def admin?(user)
    owner_id == user.id
  end

  def ownership_candidates
    company.ownership_candidates.where.not(id: owner_id)
  end

  # Hands the project to another member. The previous owner stays on as a
  # collaborator unless they are leaving the company or the project is private,
  # which has no collaborators; a collaborator row for the new owner goes, since
  # ProjectCollaborator refuses a row for the project's own owner.
  def transfer_ownership_to(new_owner, keep_previous_owner: true)
    keep_previous_owner = false if visibility_private?
    transaction do
      lock!
      unless new_owner && ownership_candidates.exists?(id: new_owner.id)
        errors.add(:owner, "must be an active company member who is not a viewer or the current owner")
        raise ActiveRecord::Rollback
      end

      previous_owner = owner
      project_collaborators.where(user: new_owner).destroy_all
      update!(owner: new_owner)
      project_collaborators.create!(user: previous_owner) if keep_previous_owner
    end
    errors.empty?
  rescue ActiveRecord::RecordInvalid => e
    errors.add(:base, e.record.errors.full_messages.to_sentence)
    false
  end

  # Returns all member users (owner first, then collaborators)
  def member_users
    collaborator_ids = project_collaborators.pluck(:user_id)
    User.where(id: [ owner_id ] + collaborator_ids)
        .order(Arel.sql("CASE WHEN id = #{owner_id} THEN 0 ELSE 1 END"))
  end

  # The members #accessible_by? admits, in one query instead of one per member. Every
  # member is the owner or a collaborator by construction, so of that predicate only
  # the active company membership is left to check — keep the two in step. It is what
  # BoardTask validates an assignee against: a collaborator whose membership was
  # revoked keeps a project_collaborators row but can no longer be assigned.
  def assignable_users
    member_users.where(id: CompanyMembership.active.where(company_id: company_id).select(:user_id))
  end

  # The members, less anyone put on the project with an invitation still pending:
  # they are not in the project until they accept.
  def joined_member_users
    member_users.where.not(id: CompanyMembership.invited.where(company_id: company_id).select(:user_id))
  end

  INSIGHTS_DEFAULTS = { "export" => false, "project_id" => nil }.freeze

  # The export switch and the Insights project it maps to (docs/design/insights-otlp-relay.md §3).
  # Bumping and reading the counter in one UPDATE row-locks the project until the
  # transaction ends, so concurrent creates get distinct numbers. The counter only
  # grows: a deleted task's number is never handed out again.
  def next_task_number!
    self.class.connection.select_value(self.class.sanitize_sql_array([ <<~SQL.squish, id ]))
      UPDATE projects SET last_task_number = last_task_number + 1 WHERE id = ? RETURNING last_task_number
    SQL
  end

  def insights_settings
    stored = settings.is_a?(Hash) && settings["insights"].is_a?(Hash) ? settings["insights"] : {}
    INSIGHTS_DEFAULTS.merge(stored.slice(*INSIGHTS_DEFAULTS.keys))
  end

  def insights_connection
    Integration.active.find_by(company_id: company_id, project_id: nil, provider: "insights")
  end

  def exports_to_insights?
    insights_settings["export"] == true && Insights::Config.enabled? && insights_connection.present?
  end

  private

  def generate_slug
    return if slug.present?

    # parameterize drops what it cannot transliterate, so a name like "Проект" gives "".
    base_slug = name.to_s.tr("_", " ").parameterize.presence || "project"
    self.slug = base_slug

    # Ensure uniqueness within company
    counter = 1
    while company && Project.exists?(company: company, slug: slug)
      self.slug = "#{base_slug}-#{counter}"
      counter += 1
    end
  end

  # A hidden project can stay with an owner who left the company, when nobody
  # its visibility lets in is there to take it (docs/design/project-visibility.md).
  def owner_belongs_to_company
    return unless owner && company
    return if HIDING_VISIBILITIES.include?(visibility.to_s) && persisted? && !will_save_change_to_owner_id?
    return if owner.company_memberships.active.exists?(company_id: company_id)

    errors.add(:owner, "must have an active membership in the project's company")
  end

  def private_has_no_collaborators
    return unless project_collaborators.exists?

    errors.add(:visibility, "can't be private while the project has members besides its owner. Remove them first")
  end

  # The sessions go with their logs in the daily purge (Sessions::DetachedPurge), which
  # waits for each runtime to be released; deleting them here would refuse while one runs.
  def mark_sessions_for_purge
    @detached_session_ids = terminal_sessions.ids
    terminal_sessions.update_all(purge_requested_at: Time.current)
  end

  # After the commit, so a rolled-back delete stops nothing; the project is gone by then,
  # so a session that cannot be cancelled is logged rather than failing the delete. A
  # session already finishing ends by itself.
  def cancel_active_sessions
    TerminalSession.active.where(id: @detached_session_ids).find_each do |session|
      Sessions::Lifecycle.cancel(session, error_message: "Project deleted")
    rescue StandardError => e
      Rails.logger.error("[Project#destroy] session=#{session.id} not cancelled: #{e.class}: #{e.message}")
    end
  end
end
