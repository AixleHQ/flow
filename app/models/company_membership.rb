# frozen_string_literal: true

class CompanyMembership < ApplicationRecord
  extend Enumerize

  # State machine (invited -> active, suspend/reactivate, revoke)
  include CompanyMembershipStateMachine

  # Onboarding answers live per membership: a person can hold a different role
  # in each company, pick different agents, and MUST authenticate a separate
  # agent credential per company so vendor spend is billed to the company that
  # incurred it.
  AGENT_LANGUAGES = %w[en ru es zh fr de ja pt it pl uk].freeze
  POSITIONS = %w[engineering product design qa marketing operations finance executive other].freeze
  # The role values onboarding sent before positions became areas. An onboarding
  # page loaded before that release still sends them, and enumerize would store
  # nil for an unknown value. Remove once that release has fully rolled out.
  LEGACY_POSITIONS = { "dev" => "engineering", "pm_po_ba" => "product", "designer" => "design",
                       "cto" => "executive" }.freeze
  AVAILABLE_AGENTS = AgentRuntime.ids.freeze

  # Associations
  belongs_to :user
  belongs_to :company
  belongs_to :invited_by, class_name: "User", optional: true
  # Set on the rows an agency's people hold in its clients (docs/design/agency-partners.md
  # §6.2). Agencies::AccessSync owns those rows; the client cannot change them.
  belongs_to :agency, optional: true

  # Deterministic "default company" ordering: oldest accepted membership first.
  # Explicit NULLS FIRST (Postgres defaults to NULLS LAST on ASC) so legacy
  # rows without accepted_at never make the NEWEST company the default; id
  # breaks ties.
  scope :default_order, -> { order(Arel.sql("accepted_at ASC NULLS FIRST"), :id) }

  # Every membership still on the books: invited, active or suspended.
  scope :not_revoked, -> { where.not(state: "revoked") }
  # Invited, suspended or revoked: everything but a member in good standing.
  scope :not_active, -> { where.not(state: "active") }
  # Who can be put on a project: a member, or someone whose invitation is still
  # open. Project access itself still wants an active membership.
  scope :active_or_invited, -> { where(state: %w[active invited]) }
  # What lets a person in: an active membership of a company not pending
  # deletion. The rows stay as they are, so restoring the company gives every
  # member their access back.
  scope :usable, -> { active.where.not(company_id: Company.pending_deletion.select(:id)) }
  scope :of_companies_pending_deletion, -> { where(company_id: Company.pending_deletion.select(:id)) }
  scope :direct, -> { where(agency_id: nil) }
  scope :delegated, -> { where.not(agency_id: nil) }
  # A soft-deleted user cannot sign in, so their membership protects nobody as
  # "another owner/admin" or as a project heir (User#soft_delete! leaves it active).
  scope :of_present_users, -> { joins(:user).where(users: { deleted_at: nil }) }
  # Who counts as "another owner/admin" when `user` goes. A soft-deleted user takes
  # no live administrator away, so soft-deleted peers count for them: one of several
  # can go, but not the last, whom User#restore! could still bring back.
  scope :standing_in_for, ->(user) { user.deleted? ? all : of_present_users }

  # An owner is an admin who also holds the company's billing, its workers and the
  # way in (sign-in methods, identity providers, SCIM, the domain), and decides who
  # else is an owner. Every admin right is an owner's too.
  ADMINISTERING_ROLES = %w[admin owner].freeze
  OWNERSHIP_CANDIDATE_ROLES = %w[employee admin owner].freeze
  LAST_OWNER = "Cannot demote or remove the last owner. Make someone else an owner first."

  # Per-company role lives ONLY here (platform-level super_admin is users.super_admin)
  enumerize :role, in: %i[employee admin viewer owner], default: :employee, predicates: true, scope: true

  scope :administering, -> { where(role: ADMINISTERING_ROLES) }
  scope :owners, -> { where(role: "owner") }

  def admin? = ADMINISTERING_ROLES.include?(role.to_s)
  enumerize :position, in: POSITIONS, predicates: true

  def position=(value)
    super(LEGACY_POSITIONS.fetch(value.to_s, value))
  end

  # ── SCIM (CAP-6) ──
  # A customer's directory sees a membership as a User: the person exists
  # globally, but the directory only owns their presence in ITS company.
  def self.scim_resource_type = Scimitar::Resources::User

  def self.scim_attributes_map
    {
      id: :id,
      externalId: :scim_external_id,
      userName: :scim_user_name,
      name: { givenName: :scim_given_name, familyName: :scim_family_name },
      emails: [ { match: "type", with: "work", using: { value: :scim_user_name, primary: false } } ],
      active: :scim_active
    }
  end

  # `userName` is deliberately NOT mutable. A directory owns its members'
  # presence in its own company, not who they are: letting it PATCH userName
  # would let it repoint an existing membership — with whatever role that row
  # held — at an unrelated global account, and detach the original holder. The
  # address is set once, at provisioning; changing it is an account-level act
  # that belongs to the person, not to a directory. This list alone does not
  # enforce that — Scimitar never consults it on writes — #scim_user_name= does.
  def self.scim_mutable_attributes = %i[scim_given_name scim_family_name scim_active]

  def self.scim_queryable_attributes
    { "userName" => { column: User.arel_table[:email], associations: [ :user ] } }
  end

  def self.scim_timestamps_map = { created: :created_at, lastModified: :updated_at }

  # Included AFTER the maps above: the mixin reads them at include time and
  # raises "You must define ::scim_resource_type" if they are not there yet.
  include Scimitar::Resources::Mixin

  # The directory's own identifier for this person. Kept so a rename on their
  # side does not look like a new person on ours.
  def scim_external_id = user&.id&.to_s

  def scim_user_name = user&.email

  # Provisioning creates the global User if this is the first company to know
  # them, and always creates the membership. It never creates an identity: the
  # first real sign-in does that (AD-10).
  #
  # On an EXISTING membership the address is ignored: the person on the row and
  # their global email stay as they are. Scimitar checks only the schema's
  # mutability on writes, never ::scim_mutable_attributes, so a PUT (replace)
  # reaches this setter with whatever userName the directory sent. Ignored
  # rather than refused so the rest of a full-resource PUT (e.g. `active: false`)
  # still applies.
  def scim_user_name=(value)
    email = value.to_s.strip.downcase
    return if email.blank?
    return if persisted? && user.present?

    self.user = User.find_or_initialize_by(email: email).tap do |u|
      u.name = u.name.presence || email.split("@").first
      u.save!
    end
    self.company ||= ScimCurrent.company
  end

  def scim_given_name = user&.name.to_s.split(" ").first
  def scim_family_name = user&.name.to_s.split(" ")[1..]&.join(" ")

  def scim_given_name=(value)
    @scim_given = value
    @scim_name_pending = true
  end

  def scim_family_name=(value)
    @scim_family = value
    @scim_name_pending = true
  end

  # `active` is the whole deprovisioning story: a directory flips it to false
  # when someone leaves, and that must be the SAME transition a human removal
  # makes, not a parallel path into the same row.
  def scim_active = active?

  def scim_active=(value)
    wanted = ActiveModel::Type::Boolean.new.cast(value)
    @scim_active_target = wanted
  end

  # Applied after save so the state machine runs on a persisted row.
  after_save :apply_scim_active_target, if: -> { defined?(@scim_active_target) && !@scim_active_target.nil? }
  # User#name is shared by every company the person belongs to, so only the
  # directory that owns their verified domain, holding them as an active member,
  # may write it. Declared after the active target so a provisioning that
  # activates the member is seen as active here.
  after_save :apply_scim_name, if: -> { @scim_name_pending }

  # Validations
  validates :user_id, uniqueness: { scope: :company_id, message: "already has a membership in this company" }
  validates :preferred_agent_language, inclusion: { in: AGENT_LANGUAGES }, allow_nil: true
  validate :selected_agents_valid
  validate :runtime_order_valid
  validate :cannot_remove_last_admin, on: :update
  validate :cannot_remove_last_owner, on: :update
  validate :owner_is_direct
  before_destroy :refuse_to_remove_last_admin, unless: -> { destroyed_by_association&.active_record == Company }
  validate :owned_projects_have_an_heir, on: :update
  validate :viewer_promotion_allowed, on: :update

  # A viewer finished onboarding without the agent step. Promotion reopens it
  # even when credentials already exist here, so write access never arrives
  # without the member passing that step.
  before_update :reopen_onboarding_after_promotion, if: :promoted_from_viewer?

  # Ransack (members search: by the member's name/email through :user)
  def self.ransackable_attributes(_auth_object = nil)
    %w[role state created_at]
  end

  def self.ransackable_associations(_auth_object = nil)
    %w[user]
  end

  # Invitation link token. The token embeds the membership state AND the
  # invitation timestamp, so any state transition (accept/revoke/suspend) OR a
  # re-invite/re-send (which touches invited_at) invalidates all outstanding
  # tokens — a revoked-then-reinvited membership must not revalidate old links.
  #
  # `expires_in` counts from when a link is generated, and the reminder mail
  # generates a fresh one days after invited_at. The expired flag ends every
  # link at invited_at + 7 days, the deadline the reminder and the members page
  # state.
  INVITATION_VALID_FOR = 7.days

  generates_token_for :invitation, expires_in: INVITATION_VALID_FOR do
    [ state, invited_at&.to_i, invitation_expired? ]
  end

  def invitation_expired?
    invited? && invited_at.present? && invited_at <= INVITATION_VALID_FOR.ago
  end

  # A revoked member keeps no live company streams: kill their cable
  # connections so open sockets re-authenticate (and lose company channels).
  after_update_commit :disconnect_user_cables, if: -> { saved_change_to_state? && state == "revoked" }
  # ...and no running session: each gate a container reaches re-checks the
  # membership (TerminalSession#owner_entitled?), and the sessions themselves
  # are stopped so nothing keeps working on the company's repositories.
  after_update_commit :stop_company_sessions, if: -> { saved_change_to_state? && state == "revoked" }
  # ...and no personal Google connection made through the company's client.
  after_update_commit :drop_google_connections, if: -> { saved_change_to_state? && state == "revoked" }

  # In-transaction (not _commit): the transfer and the revocation must land
  # together, or a crash between them leaves projects owned by a non-member.
  after_update :reassign_owned_projects, if: -> { saved_change_to_state? && state == "revoked" }
  after_update_commit :shelve_kept_projects, if: -> { saved_change_to_state? && state == "revoked" }

  # A fresh invited_at (resend / re-invite) starts a new 7-day window, so the
  # one-shot reminder must be allowed to fire again for it.
  before_save :clear_reminded_at, if: :invited_at_changed?

  # Notifications, all _commit so nothing is mailed for a rolled-back change.
  after_update_commit :notify_invitation_accepted, if: -> { saved_change_to_state? && state == "active" && state_before_last_save == "invited" }
  after_update_commit :notify_access_revoked, if: -> { saved_change_to_state? && state == "revoked" && !delegated? }
  after_update_commit :notify_role_changed, if: -> { saved_change_to_role? && !delegated? }
  # The person may still hold the agency's access here once their own row is gone.
  after_update_commit :restore_agency_access, if: -> { saved_change_to_state? && state == "revoked" && !delegated? }
  # A domain sign-in that waits for approval (Auth::DomainAutoJoin) is a request to every
  # admin; any one admin's answer, or the request going away, closes it for all of them.
  after_create_commit :announce_join_request, if: :join_request?
  after_commit :resolve_join_request, on: %i[update destroy], if: :join_request_answered?
  after_update_commit :leave_project_teams, if: -> {
    (saved_change_to_state? && state == "revoked") || (saved_change_to_role? && viewer?)
  }

  # ── Onboarding (per company) ────────────────────────────────────────────────

  def onboarding_completed?
    onboarding_state == "completed"
  end

  # Deliberately a DIRECT query rather than the has_many above: these run on
  # memberships taken from User#active_memberships, and reading an association
  # off an already-loaded collection is exactly what Bullet's "USE eager
  # loading" gate rejects — while eager-loading it unconditionally trips the
  # opposite "AVOID eager loading" gate on every request that needs no
  # credentials. See User#active_memberships_with_company for the same tension.
  # Newest first, id breaking ties: without an ORDER BY Postgres returns these
  # in whatever order it likes, and the newest goes first among runtimes missing
  # from #runtime_order.
  def credentials_scope
    AgentCredential.usable_by(self).order(created_at: :desc, id: :desc)
  end

  def delegated? = agency_id.present?

  # Loaded once per instance: the current-user props serialise the credentials,
  # list the configured agent types and evaluate needs_agent_setup? on every
  # request, which was three queries for one set of rows.
  def credentials
    @credentials ||= Agents::RuntimeOrder.sort(credentials_scope.to_a, runtime_order)
  end

  # Agent types this member has authenticated FOR THIS COMPANY, in their runtime order.
  def configured_agents
    credentials.map(&:agent_type)
  end

  # Deliberately LIVE, unlike #credentials: this gates the onboarding `complete`
  # transition (can_complete_onboarding?), and a credential created earlier in
  # the same request must not be answered from a stale list.
  def has_configured_agents?
    credentials_scope.exists?
  end

  # The runtime a step that pins none starts on now: the first in the member's
  # order that can start a session (docs/design/runtime-order.md).
  def default_agent_runtime
    Agents::RuntimeOrder.pick(credentials, runtime_order)&.agent_type
  end

  # A viewer is read-only, so they never run an agent and onboarding must not
  # demand one. Per-company now: viewer in one company, employee in another.
  def onboarding_requires_agent?
    !viewer?
  end

  def can_complete_onboarding?
    onboarding_profile_complete? && (viewer? || has_configured_agents?)
  end

  # Looking around the app needs no agent; running anything still does, and
  # SessionService refuses those launches until one is connected.
  def can_skip_agent_setup?
    onboarding_requires_agent? && onboarding_profile_complete? && !has_configured_agents?
  end

  def onboarding_profile_complete?
    position.present? && preferred_agent_language.present?
  end

  # Finished onboarding here, but now needs an agent this company has none for —
  # e.g. promoted from viewer to employee. Drives the sidebar nudge and the
  # re-open below.
  def needs_agent_setup?
    # Reads the memoized list: this runs during serialisation, where the
    # credentials have already been loaded.
    onboarding_completed? && onboarding_requires_agent? && credentials.none?
  end

  # A viewer is shown tour B, anyone who can run things tour A
  # (docs/design/product-tour.md). A promoted viewer has not finished tour A, so
  # Getting started comes back for them with every card.
  def product_tour_variant
    viewer? ? "b" : "a"
  end

  def product_tour_finished?(variant = product_tour_variant)
    public_send(:"product_tour_#{variant}_finished_at").present?
  end

  def getting_started_pending?
    onboarding_completed? && !product_tour_finished?
  end

  # Finished covers skipped: either way the member has seen the tour.
  def finish_product_tour!(variant)
    raise ArgumentError, "unknown product tour #{variant.inspect}" unless %w[a b].include?(variant)
    return if product_tour_finished?(variant)

    update!("product_tour_#{variant}_finished_at": Time.current)
  end

  # Called after a role change or an accepted invitation: send the member back
  # through the agent steps rather than leaving them at empty agent pickers.
  # Returns true when onboarding was re-opened, so callers can redirect.
  def reopen_onboarding_if_setup_needed!
    return false unless needs_agent_setup?

    aasm(:onboarding_state).fire(:reopen)
    save!
    true
  end

  def promoted_from_viewer?
    role_changed? && attribute_was(:role) == "viewer" && !viewer?
  end

  def agent_models_by_type
    credentials.each_with_object({}) do |cred, hash|
      models = fetch_or_cache_agent_models(cred)

      hash[cred.agent_type] = models.map do |m|
        { model_id: m[:model_id] || m["model_id"], display_name: m[:display_name] || m["display_name"], description: m[:description] || m["description"],
          reasoning_effort_levels: m.key?(:reasoning_effort_levels) ? m[:reasoning_effort_levels] : m["reasoning_effort_levels"] }
      end
    end
  end

  # default_model is the one a session launches with when no model is picked,
  # so the New Session form can name it instead of "runtime selects". Each model
  # carries the reasoning-effort levels it takes: what the vendor's catalogue says,
  # where it says it, else the registry's rule (AgentRuntime#reasoning_effort_levels).
  # The model pickers offer them as they are. A credential whose runtime is no
  # longer in the registry gets no levels, the same as ReasoningEffortValidator
  # treats it, instead of failing every page that renders a model picker.
  def agent_models_for_props
    default_models = credentials.to_h { |cred| [ cred.agent_type, cred.default_model ] }

    agent_models_by_type.map do |agent_type, models|
      runtime = AgentRuntime.all.find { |r| r.id == agent_type }
      # Every model picker is a Mantine Select, which throws on a repeated value and takes
      # the whole page down with it; a vendor catalogue is not trusted to be unique.
      models = models.uniq { |m| m[:model_id] }
      models = models.map do |m|
        m.merge(reasoning_effort_levels: runtime&.reasoning_effort_levels(m[:model_id], offered: m[:reasoning_effort_levels]) || [])
      end
      { agent_type: agent_type, models: models, default_model: default_models[agent_type] }
    end
  end

  # The company's projects this person collaborates on. For a pending invitation,
  # the projects they reach once they accept.
  def collaborated_projects
    company.projects.where(id: ProjectCollaborator.where(user_id: user_id).select(:project_id))
  end

  # Revokes the membership after handing each owned project to the member
  # chosen for it (`{ project_id => user_id }`). Projects left out still go to
  # the heir. Only a project open to the company's admins can be chosen for: a
  # hidden one is not the remover's to give away, whoever asks. Nothing changes
  # unless every handover and the revocation succeed.
  def revoke_with_handover(heir_ids_by_project_id = {})
    return false unless may_revoke?

    revoked = false
    transaction do
      heir_ids_by_project_id.each do |project_id, heir_id|
        project = chosen_for_projects.find_by(id: project_id)
        next if project&.transfer_ownership_to(User.find_by(id: heir_id), keep_previous_owner: false)

        errors.add(:base, project ? "#{project.name}: #{project.errors.full_messages.to_sentence}" : "Project #{project_id} is not one this member hands over")
        raise ActiveRecord::Rollback
      end

      aasm(:state).fire(:revoke)
      raise ActiveRecord::Rollback unless save

      revoked = true
    end
    restore_attributes([ :state ]) unless revoked
    revoked
  end

  # The company's oldest active admin, not soft-deleted, excluding a given user — the canonical
  # heir-selection rule used when a project owner is revoked or permanently
  # deleted. Shared so both paths always agree on whom to pick.
  def self.heir_for(company, excluding_user:, owners_only: false)
    heirs = company.company_memberships
                   .active
                   .direct
                   .administering
                   .of_present_users
                   .where.not(user_id: excluding_user.id)
    heirs = heirs.where(role: "owner") if owners_only
    heirs.default_order.first
  end

  private

  def apply_scim_name
    @scim_name_pending = false
    return unless user && active? && scim_domain_owned_by_company?

    full = [ @scim_given, @scim_family ].compact_blank.join(" ")
    user.update!(name: full) if full.present?
  end

  def apply_scim_active_target
    target = @scim_active_target
    @scim_active_target = nil

    with_lock do
      if target
        # Auto-acceptance is only safe inside the domain this company
        # demonstrably owns (the AD-17 trust anchor). Anyone else is left
        # `invited` and has to accept, exactly as a hand-written invitation
        # requires — a directory must not be able to conscript an arbitrary
        # existing account into its company.
        if scim_domain_owned_by_company?
          accept! if may_accept?
          reactivate! if may_reactivate?
        elsif may_reactivate?
          reactivate!
        end
      elsif may_revoke?
        revoke!
      end
    end
  end

  def scim_domain_owned_by_company?
    domain = user&.email.to_s.split("@").last
    domain.present? && company&.domain_verified? && company.email_domain.to_s.casecmp?(domain)
  end

  # Fetch the model list for a credential, caching per-credential (not globally —
  # the old key collided across users, so one user's fallback poisoned everyone).
  # API-sourced lists are cached for a day; fallback lists only briefly, so a
  # transient API failure or an expired token doesn't pin a stale list for 24h.
  # The cache is also busted whenever the credential's auth data changes
  # (re-auth / refreshed token) — see AgentCredential#invalidate_models_cache.
  def fetch_or_cache_agent_models(cred)
    cache_key = cred.models_cache_key
    cached = Rails.cache.read(cache_key)
    return cached if cached

    # A condemned login stays condemned. An empty model list is not cached, so
    # asking the vendor again would refresh and report RefreshFailed on every
    # page that loads agent models. Re-auth is what clears the status.
    return [] if cred.error?

    adapter = AgentCredentialsService.for(cred.agent_type).adapter
    result = adapter.fetch_available_models_with_source(cred.config_data, credential: cred)
    models = result[:models] || []

    if models.any?
      ttl = result[:source] == :api ? 1.day : 1.hour
      Rails.cache.write(cache_key, models, expires_in: ttl)
    end

    models
  rescue Encryptable::DecryptionError => e
    Rails.logger.error("[CompanyMembership] #{e.message}")
    []
  end

  def set_onboarding_completed_at
    self.onboarding_completed_at = Time.current
  end

  def mark_agent_setup_skipped
    self.onboarding_completed_at = self.agent_setup_skipped_at = Time.current
  end

  def clear_onboarding_completion
    self.onboarding_completed_at = nil
    self.agent_setup_skipped_at = nil
  end

  def reopen_onboarding_after_promotion
    aasm(:onboarding_state).fire(:reopen) if onboarding_completed? && !delegated?
  end

  # Product rule (flow-dev #2025): a viewer becomes Employee first, never Admin
  # in one step. A re-invite of a revoked viewer is a fresh invitation in the
  # new role, so neither rule applies to it.
  def viewer_promotion_allowed
    return unless promoted_from_viewer?
    return if delegated?
    return if attribute_was(:state) == "revoked"

    errors.add(:role, "of a viewer can only change to Employee") unless employee?
    errors.add(:base, "Only an active viewer can be promoted") unless attribute_was(:state) == "active" && active?
  end

  def selected_agents_valid
    return if selected_agents.blank?

    invalid_agents = selected_agents - AVAILABLE_AGENTS
    return if invalid_agents.empty?

    errors.add(:selected_agents, "contains invalid agents: #{invalid_agents.join(', ')}")
  end

  def runtime_order_valid
    unknown = runtime_order - AVAILABLE_AGENTS
    errors.add(:runtime_order, "contains unknown runtimes: #{unknown.join(', ')}") if unknown.any?
    errors.add(:runtime_order, "lists a runtime twice") if runtime_order.uniq.size != runtime_order.size
  end

  def becoming_revoked?
    state == "revoked" && attribute_was(:state) != "revoked"
  end

  def heir_membership
    return @heir_membership if defined?(@heir_membership)

    @heir_membership = self.class.heir_for(company, excluding_user: user)
  end

  def owner_heir_membership
    return @owner_heir_membership if defined?(@owner_heir_membership)

    @owner_heir_membership = self.class.heir_for(company, excluding_user: user, owners_only: true)
  end

  # Project#owner_belongs_to_company requires the owner to hold an ACTIVE
  # membership, so a revoked owner does not merely look untidy — it makes every
  # project they own fail validation on any later save. Refuse the revocation
  # when there is nowhere to move them.
  def owned_projects_have_an_heir
    return unless becoming_revoked?
    return unless chosen_for_projects.exists?
    return if heir_membership

    errors.add(:base,
               "Cannot remove a member who owns projects while the company has no other admin " \
               "to transfer them to")
  end

  # Guarded by owned_projects_have_an_heir above, so heir_membership is present
  # whenever a project open to the admins is left to move.
  def reassign_owned_projects
    handed_over_projects.find_each do |project|
      heir = project.visibility_company_owners? ? owner_heir_membership : heir_membership
      next if project.transfer_ownership_to(heir.user, keep_previous_owner: false)

      raise ActiveRecord::RecordInvalid, project
    end
  end

  # A project goes only to someone its visibility already lets in
  # (docs/design/project-visibility.md): one open to the admins to an admin, one
  # open to the owners to another owner. A private project, and an owners' one
  # while the company has no other owner, stays with the member who leaves.
  def handed_over_projects
    owned = company.projects.where(owner_id: user_id)
    owner_heir_membership ? owned.without_visibility(:private) : owned.with_visibility(:company_admins)
  end

  def chosen_for_projects
    company.projects.where(owner_id: user_id).with_visibility(:company_admins)
  end

  # Runs after the handover committed, so what the member still owns here is
  # what stayed with them.
  def shelve_kept_projects
    company.projects.where(owner_id: user_id).find_each do |project|
      PrivateProjectShelf.new(project).shelve!
    end
  end

  def clear_reminded_at
    self.reminded_at = nil
  end

  # Only when someone actually invited them: a domain auto-join has no inviter,
  # and self-accepted invites would mail the acceptor their own news.
  def leave_project_teams
    reason = revoked? ? "no longer a member of the company" : "now a viewer, and viewers can't start runs"
    ProjectTeams::Management.prune!(user, company_id: company_id, reason: reason)
  end

  def notify_invitation_accepted
    return if invited_by_id.blank? || invited_by_id == user_id

    MembershipMailer.invitation_accepted(self).deliver_later
    Notifications.publish("membership.invitation_accepted", subject: self, company: company, actor: user)
  end

  def join_request?
    invited? && invited_by_id.nil?
  end

  def join_request_answered?
    return invited_by_id.nil? && state == "invited" if destroyed?

    saved_change_to_state? && state_before_last_save == "invited" && invited_by_id.nil?
  end

  def announce_join_request
    Notifications.publish("membership.join_requested", subject: self, company: company, actor: user)
  end

  def resolve_join_request
    Notifications.resolve("membership.join_requested", subject: self, by: Current.user_session&.user,
                                                       resolution: active? && !destroyed? ? "approved" : "declined")
  end

  # A revocation that is part of deleting the whole account is not worth mailing
  # about — the account is gone.
  def notify_access_revoked
    return if user.deleted?

    MembershipMailer.access_revoked(self).deliver_later
  end

  # Skipped while the membership is still `invited`: the role is part of the
  # invitation itself, so a change before acceptance is not news yet. Also
  # skipped on the create-then-set path where there is no previous role.
  def notify_role_changed
    previous_role = role_before_last_save
    return if previous_role.blank? || invited? || revoked?

    MembershipMailer.role_changed(self, previous_role).deliver_later
    Notifications.publish("membership.role_changed", subject: self, company: company,
                                                     actor: Current.user_session&.user,
                                                     previous_role: previous_role.to_s)
  end

  def drop_google_connections
    GoogleWorkspace::DropConnectionsJob.perform_later(user_id, company_id)
  end

  def stop_company_sessions
    TerminalSession.active.where(user_id: user_id, company_id: company_id).find_each do |session|
      Sessions::Lifecycle.fail(session, error_message: "Stopped: the owner's membership was revoked")
    rescue StandardError => e
      Rails.logger.warn("[CompanyMembership] Failed to stop session #{session.id} for revoked user #{user_id}: #{e.message}")
    end
  end

  def disconnect_user_cables
    ActionCable.server.remote_connections.where(current_user: user).disconnect
  rescue StandardError => e
    Rails.logger.warn("[CompanyMembership] Failed to disconnect cables for user #{user_id}: #{e.message}")
  end

  # Guard: the company's sole active admin membership cannot be demoted or
  # moved out of the active state (revoked/suspended).
  def cannot_remove_last_admin
    return if delegated?

    was_active_admin = ADMINISTERING_ROLES.include?(attribute_was(:role).to_s) && attribute_was(:state) == "active"
    return unless was_active_admin
    return if admin? && state == "active"
    return if others_active_as?(ADMINISTERING_ROLES)

    errors.add(:base, "Cannot demote or remove the last admin")
  end

  def cannot_remove_last_owner
    return unless attribute_was(:role).to_s == "owner" && attribute_was(:state) == "active"
    return if owner? && state == "active"
    return if others_active_as?("owner")

    errors.add(:base, LAST_OWNER)
  end

  def owner_is_direct
    errors.add(:role, "cannot be Owner for a partner agency's person") if owner? && delegated?
  end

  # Deleting the membership — the person's account going with it — is removing
  # the admin as surely as demoting them. Deleting the company is not.
  def refuse_to_remove_last_admin
    return if delegated?
    return unless admin? && state == "active"

    if owner? && !others_active_as?("owner")
      errors.add(:base, "Cannot remove the last owner of #{company.name}")
    elsif !others_active_as?(ADMINISTERING_ROLES)
      errors.add(:base, "Cannot remove the last admin of #{company.name}")
    else
      return
    end
    throw :abort
  end

  # Takes the company row lock first: two admins demoting each other at once
  # would otherwise each still see the other as an admin, and both commit.
  def others_active_as?(roles)
    Company.lock.find(company_id)
    company.company_memberships.active.direct.standing_in_for(user).where(role: roles).where.not(id: id).exists?
  end

  def restore_agency_access
    Agencies::AccessSync.for_user_in(company, user_id)
  end

  def set_accepted_at
    self.accepted_at = Time.current
  end
end
