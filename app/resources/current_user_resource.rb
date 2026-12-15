# frozen_string_literal: true

# Serialized as the shared `currentUser` prop (and the Profile page's
# `profile` prop). The multi-company fields depend on the REQUEST's current
# membership, which controllers pass via Alba params:
#
#   CurrentUserResource.new(user, params: { current_membership: }).to_h
#
# Without that param `current_company`/`current_role` degrade to nil
# (super admins still get "super_admin" — they have no memberships).
class CurrentUserResource < ApplicationResource
  attributes :id, :email, :name, :state, :created_at, :updated_at,
             # Global (not per-membership): who may watch this person's sessions —
             # see TerminalSession#visible_to?.
             :share_active_sessions, :share_completed_sessions, :exclude_from_teams,
             :dashboard_viewer

  # Credentials, agents and every onboarding answer belong to the CURRENT
  # MEMBERSHIP, not the user: a person authenticates a separate agent account per
  # company so vendor spend is billed to the company that incurred it.
  typelize "AgentCredential[]"
  attribute :agent_credentials do |_user|
    (params[:current_membership]&.credentials || []).map { |c| AgentCredentialResource.new(c).to_h }
  end

  typelize "string | null"
  attribute :position do |_user|
    params[:current_membership]&.position&.to_s
  end

  typelize "'chat' | 'terminal'"
  attribute :session_view do |user|
    user.session_view_for(params[:current_membership])
  end

  typelize "string | null"
  attribute :preferred_agent_language do |_user|
    params[:current_membership]&.preferred_agent_language
  end

  typelize CompanyMembership::AVAILABLE_AGENTS, multi: true
  attribute :selected_agents do |_user|
    params[:current_membership]&.selected_agents || []
  end

  typelize :string
  attribute :onboarding_state do |user|
    # Super admins never onboard; report them complete so no guard bounces them.
    next "completed" if user.super_admin?

    params[:current_membership]&.onboarding_state || "step1"
  end

  typelize "string | null"
  attribute :onboarding_completed_at do |_user|
    params[:current_membership]&.onboarding_completed_at
  end

  typelize "Company | null"
  attribute :current_company do |user|
    # current_membership is an element of user.active_memberships, and Alba
    # serializes attributes in declaration order — so :company has to be
    # preloaded here, before this reads it, not only in :memberships below.
    user.active_memberships_with_company
    company = params[:current_membership]&.company
    company && CompanyResource.new(company).to_h
  end

  typelize [ *CompanyMembership.role.values, "super_admin" ], nullable: true
  attribute :current_role do |user|
    next "super_admin" if user.super_admin?

    params[:current_membership]&.role&.to_s
  end

  typelize "Membership[]"
  attribute :memberships do |user|
    # Memoized on the User instance — this resource renders on EVERY request
    # (InertiaRails.always) and the policy predicates share the same load. The
    # company preload happens on first dereference, so predicate-only callers
    # never eager-load an association they don't touch.
    user.active_memberships_with_company.map { |m| MembershipResource.new(m).to_h }
  end

  typelize CompanyMembership::AVAILABLE_AGENTS, multi: true
  attribute :configured_agents do |_user|
    params[:current_membership]&.configured_agents || []
  end

  typelize CompanyMembership::AVAILABLE_AGENTS, nullable: true
  attribute :default_agent_runtime do |_user|
    params[:current_membership]&.default_agent_runtime
  end

  # Drives the "connect an agent" nudge: onboarding skipped the agent step for a
  # viewer who has since been given a role that can actually run things.
  typelize :boolean
  attribute :needs_agent_setup do |_user|
    params[:current_membership]&.needs_agent_setup? || false
  end

  # The user menu's Start product tour reads it on every page
  # (docs/design/product-tour.md). Nil without a membership: no tour to give.
  typelize "{ variant: 'a' | 'b'; aFinished: boolean; bFinished: boolean; helloFlowAvailable: boolean } | null"
  attribute :product_tour do |_user|
    membership = params[:current_membership]
    next nil unless membership

    { variant: membership.product_tour_variant,
      a_finished: membership.product_tour_finished?("a"),
      b_finished: membership.product_tour_finished?("b"),
      hello_flow_available: ProductTour.hello_flow_available? }
  end

  # The agencies whose console this person may open (docs/design/agency-partners.md §8.1):
  # the user menu's Agency item and the switcher's group names.
  typelize "{ id: number; slug: string; name: string; role: 'admin' | 'member' }[]"
  attribute :agencies do |user|
    next [] unless Agencies.enabled?

    AgencyMembership.active.joins(:agency).merge(Agency.with_state(:active, :suspended)).where(user_id: user.id)
                    .order("agencies.name").pluck("agencies.id", "agencies.slug", "agencies.name", :role)
                    .map { |id, slug, name, role| { id: id, slug: slug, name: name, role: role } }
  end
end
