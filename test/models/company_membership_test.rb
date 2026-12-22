# frozen_string_literal: true

require "test_helper"

class CompanyMembershipTest < ActiveSupport::TestCase
  include ActionCable::TestHelper

  setup do
    @company = create(:company)
    @user = create(:user)
  end

  # === state machine ===

  test "starts invited and accept! moves to active setting accepted_at" do
    membership = create(:company_membership, :invited, user: @user, company: @company)
    assert membership.invited?
    assert_nil membership.accepted_at

    assert membership.accept!
    assert membership.reload.active?
    assert membership.accepted_at.present?
  end

  test "revoke! works from invited, active and suspended" do
    %i[invited suspended].each do |state|
      membership = create(:company_membership, state, user: create(:user), company: @company)
      assert membership.revoke!
      assert membership.reload.revoked?
    end

    active = create(:company_membership, user: create(:user), company: @company)
    assert active.revoke!
    assert active.reload.revoked?
  end

  test "suspend and reactivate cycle" do
    membership = create(:company_membership, user: @user, company: @company)
    assert membership.suspend!
    assert membership.suspended?
    assert membership.reactivate!
    assert membership.active?
  end

  test "accept is not allowed from active" do
    membership = create(:company_membership, user: @user, company: @company)
    assert_not membership.may_accept?
  end

  # === role predicates ===

  test "role predicates" do
    assert create(:company_membership, user: @user, company: @company).employee?
    assert create(:company_membership, :admin, user: create(:user), company: @company).admin?
    assert create(:company_membership, :viewer, user: create(:user), company: @company).viewer?
  end

  test "an owner is an admin as well, and an admin is not an owner" do
    owner = create(:company_membership, :owner, user: @user, company: @company)
    admin = create(:company_membership, :admin, user: create(:user), company: @company)

    assert owner.owner?
    assert owner.admin?
    assert_not admin.owner?
    assert_equal [ owner, admin ].sort_by(&:id), @company.company_memberships.administering.order(:id).to_a
  end

  # === uniqueness ===

  test "user can have only one membership per company" do
    create(:company_membership, user: @user, company: @company)
    dup = build(:company_membership, user: @user, company: @company)
    assert_not dup.valid?
    assert dup.errors[:user_id].present?

    other_company = create(:company)
    assert build(:company_membership, user: @user, company: other_company).valid?
  end

  # === last-admin guard ===

  test "demoting the sole active admin is invalid" do
    admin = create(:company_membership, :admin, user: @user, company: @company)
    admin.role = "employee"
    assert_not admin.valid?
    assert_includes admin.errors[:base].to_sentence, "last admin"
  end

  # The controllers never use the bang transitions (aasm 6 raises
  # RecordInvalid from those); they fire the event and then `save`, so the
  # last-admin guard surfaces as a validation error. Assert that same path.
  test "revoking the sole active admin is blocked" do
    admin = create(:company_membership, :admin, user: @user, company: @company)

    admin.aasm(:state).fire(:revoke)
    assert_not admin.save
    assert_includes admin.errors[:base].to_sentence, "last admin"
    assert admin.reload.active?
  end

  test "suspending the sole active admin is blocked" do
    admin = create(:company_membership, :admin, user: @user, company: @company)

    admin.aasm(:state).fire(:suspend)
    assert_not admin.save
    assert_includes admin.errors[:base].to_sentence, "last admin"
    assert admin.reload.active?
  end

  test "the sole active admin's membership cannot be deleted either, except with its company" do
    admin = create(:company_membership, :admin, user: @user, company: @company)

    assert_not admin.destroy
    assert_includes admin.errors[:base].to_sentence, "last admin"

    @company.destroy!
    assert_not CompanyMembership.exists?(admin.id)
  end

  # Two admins demoting each other at the same moment must not both succeed:
  # the check holds the company row while it counts.
  test "the last-admin check locks the company row before counting admins" do
    admin = create(:company_membership, :admin, user: @user, company: @company)
    create(:company_membership, :admin, user: create(:user), company: @company)
    admin.role = "employee"

    assert_queries_match(/FROM "companies".*FOR UPDATE/m) { admin.save! }
  end

  test "demote is valid once a second active admin exists" do
    admin = create(:company_membership, :admin, user: @user, company: @company)
    create(:company_membership, :admin, user: create(:user), company: @company)

    admin.role = "employee"
    assert admin.valid?
    assert admin.save
  end

  test "an invited admin does not count as an active admin" do
    admin = create(:company_membership, :admin, user: @user, company: @company)
    create(:company_membership, :admin, :invited, user: create(:user), company: @company)

    admin.role = "employee"
    assert_not admin.valid?
  end

  # === last-owner guard ===

  test "the sole active owner cannot be made an admin, suspended or revoked" do
    owner = create(:company_membership, :owner, user: @user, company: @company)
    create(:company_membership, :admin, user: create(:user), company: @company)

    owner.role = "admin"
    assert_not owner.valid?
    assert_includes owner.errors[:base], CompanyMembership::LAST_OWNER

    %i[suspend revoke].each do |event|
      owner.reload.aasm(:state).fire(event)
      assert_not owner.save, event
      assert_includes owner.errors[:base], CompanyMembership::LAST_OWNER
    end
    assert owner.reload.active?
    assert owner.owner?
  end

  test "the sole active owner's membership cannot be deleted, even with other admins" do
    owner = create(:company_membership, :owner, user: @user, company: @company)
    create(:company_membership, :admin, user: create(:user), company: @company)

    assert_not owner.destroy
    assert_includes owner.errors[:base].to_sentence, "last owner of #{@company.name}"
  end

  test "an owner steps down once another owner is active, and an invited one does not count" do
    owner = create(:company_membership, :owner, user: @user, company: @company)
    invited = create(:company_membership, :owner, :invited, user: create(:user), company: @company)

    owner.role = "admin"
    assert_not owner.valid?

    invited.accept!
    assert owner.save
    assert_equal "admin", owner.reload.role
  end

  test "an owner may step down to employee while another owner remains" do
    owner = create(:company_membership, :owner, user: @user, company: @company)
    create(:company_membership, :owner, user: create(:user), company: @company)

    owner.role = "employee"
    assert owner.save
  end

  # A soft-deleted user keeps an active membership (User#soft_delete!) but cannot
  # sign in, so they are not the "other" owner or admin that lets one step down.
  test "a soft-deleted co-owner does not let the last live owner step down, be suspended or revoked" do
    owner = create(:company_membership, :owner, user: @user, company: @company)
    create(:company_membership, :admin, user: create(:user), company: @company)
    create(:company_membership, :owner, user: create(:user), company: @company).user.soft_delete!

    owner.role = "admin"
    assert_not owner.valid?
    assert_includes owner.errors[:base], CompanyMembership::LAST_OWNER

    %i[suspend revoke].each do |event|
      owner.reload.aasm(:state).fire(event)
      assert_not owner.save, event
      assert_includes owner.errors[:base], CompanyMembership::LAST_OWNER
    end
    assert_not owner.reload.destroy
    assert_includes owner.errors[:base].to_sentence, "last owner of #{@company.name}"
    assert owner.reload.active?
  end

  test "a soft-deleted co-admin does not let the last live admin be demoted or revoked" do
    admin = create(:company_membership, :admin, user: @user, company: @company)
    create(:company_membership, :admin, user: create(:user), company: @company).user.soft_delete!

    admin.role = "employee"
    assert_not admin.valid?
    assert_includes admin.errors[:base].to_sentence, "last admin"

    admin.reload.aasm(:state).fire(:revoke)
    assert_not admin.save
    assert_includes admin.errors[:base].to_sentence, "last admin"
    assert admin.reload.active?
  end

  test "a soft-deleted owner can be demoted or revoked while a soft-deleted co-owner remains" do
    first, second, last = create_list(:company_membership, 3, :owner, company: @company)
    [ first, second, last ].each { |membership| membership.user.soft_delete! }

    assert first.update(role: "employee"), first.errors.full_messages.to_sentence
    second.revoke
    assert second.save, second.errors.full_messages.to_sentence

    last.revoke
    assert_not last.save
    assert_includes last.errors[:base], CompanyMembership::LAST_OWNER
  end

  test "heir_for skips a soft-deleted admin, however old" do
    deleted_admin = create(:user, :admin, company: @company)
    deleted_admin.company_memberships.sole.update!(accepted_at: 3.days.ago)
    live_admin = create(:user, :admin, company: @company)
    live_admin.company_memberships.sole.update!(accepted_at: 1.hour.ago)
    deleted_admin.soft_delete!

    assert_equal live_admin.id, CompanyMembership.heir_for(@company, excluding_user: @user).user_id

    live_admin.soft_delete!
    assert_nil CompanyMembership.heir_for(@company, excluding_user: @user)
  end

  test "a partner agency's person is never an owner" do
    agency = create(:agency)
    create(:agency_attachment, agency: agency, company: @company)
    consultant = create(:agency_membership, :all_clients, agency: agency, client_role: "admin").user
    Agencies::AccessSync.for_agency(agency)
    membership = CompanyMembership.find_by!(user: consultant, company: @company)

    assert_not membership.update(role: "owner")
    assert_includes membership.errors[:role], "cannot be Owner for a partner agency's person"
  end

  test "reinvite moves revoked back to invited" do
    membership = create(:company_membership, :revoked, user: @user, company: @company)

    assert membership.may_reinvite?
    assert membership.reinvite!
    assert membership.reload.invited?
  end

  test "reinvite is not allowed from active" do
    membership = create(:company_membership, user: @user, company: @company)
    assert_not membership.may_reinvite?
  end

  # === default_order (fallback company resolution) ===

  test "default_order sorts NULL accepted_at first, then oldest accepted, id as tiebreak" do
    newest = create(:company_membership, user: @user, company: create(:company), accepted_at: 1.day.ago)
    oldest = create(:company_membership, user: @user, company: create(:company), accepted_at: 3.days.ago)
    legacy = create(:company_membership, user: @user, company: create(:company), accepted_at: nil)

    assert_equal [ legacy, oldest, newest ], @user.company_memberships.default_order.to_a
  end

  # === configured_agents ordering ===

  # The run/session forms preselect configured_agents.first when the member has
  # no default credential, so an unordered scope made the choice a coin flip.
  test "configured_agents lists this company's credentials newest first" do
    membership = create(:company_membership, user: @user, company: @company)
    travel_to 2.days.ago do
      create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")
    end
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")

    assert_equal %w[claude_code cursor_cli], membership.configured_agents
  end

  # An empty model list is not cached, so a credential the refresh sweep has
  # already condemned used to 401, refresh, and report RefreshFailed on every
  # builder load. Re-auth (status back to active) is what asks the vendor again.
  test "agent_models_for_props does not refresh a credential already marked error" do
    membership = create(:company_membership, user: @user, company: @company)
    credential = create(:agent_credential, :cursor_cli, :errored, user: @user, company: @company,
                        config_data: { "accessToken" => "stale", "refreshToken" => "r1" })

    props = nil
    assert_no_error_reported { props = membership.agent_models_for_props }

    assert_equal [ { agent_type: "cursor_cli", models: [], default_model: nil } ], props
    assert_equal 1, credential.reload.refresh_failure_count
    assert_not_requested :post, Agents::CursorCliAdapter::CURSOR_MODELS_URL
    assert_not_requested :post, Agents::CursorCliAdapter::CURSOR_AUTH_URL
  end

  # The New Session form names the model a session launches with when none is
  # picked; that is AgentCredential#default_model, the one the launch resolves.
  test "agent_models_for_props exposes each credential's default model" do
    membership = create(:company_membership, user: @user, company: @company)
    create(:agent_credential, :claude_code, user: @user, company: @company,
           metadata: { "default_model" => "claude-opus-4-8" })

    props = membership.agent_models_for_props

    assert_equal 1, props.size
    assert_equal "claude_code", props.first[:agent_type]
    assert_equal "claude-opus-4-8", props.first[:default_model]
  end

  # The model pickers offer these levels as they are, so the per-model rule is
  # applied once, here on the server.
  test "agent_models_for_props gives each model the reasoning-effort levels its runtime takes for it" do
    membership = create(:company_membership, user: @user, company: @company)
    create(:agent_credential, :kiro_cli, user: @user, company: @company,
           metadata: { "kiro_models" => [ { "model_id" => "claude-opus-5.5" }, { "model_id" => "claude-sonnet-4.6" },
                                          { "model_id" => "auto" } ] })

    models = membership.agent_models_for_props.first[:models]

    assert_equal({ "claude-opus-5.5" => %w[low medium high xhigh max], "claude-sonnet-4.6" => %w[low medium high max],
                   "auto" => [] },
                 models.to_h { |m| [ m[:model_id], m[:reasoning_effort_levels] ] })
  end

  # Task #324: a level the vendor's catalogue says the model lacks is not offered, whatever
  # the registry's fallback rule would.
  test "agent_models_for_props offers the levels the catalogue lists for each model, within what the CLI takes" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    membership = create(:company_membership, user: @user, company: @company)
    cred = create(:agent_credential, :claude_code, user: @user, company: @company)
    Rails.cache.write(cred.models_cache_key, [
      { model_id: "claude-sonnet-4-6", reasoning_effort_levels: %w[low medium high max] },
      { model_id: "claude-haiku-4-5", reasoning_effort_levels: [] },
      { model_id: "claude-opus-5-5", reasoning_effort_levels: nil }
    ])

    models = membership.agent_models_for_props.first[:models]

    assert_equal({ "claude-sonnet-4-6" => %w[low medium high max], "claude-haiku-4-5" => [],
                   "claude-opus-5-5" => %w[low medium high xhigh max] },
                 models.to_h { |m| [ m[:model_id], m[:reasoning_effort_levels] ] })
  end

  # Every model picker is a Mantine Select, which throws on a repeated value and takes the
  # page down with it. Copilot CLI's catalogue listed `auto` twice on a staging account.
  test "agent_models_for_props offers each model once" do
    membership = create(:company_membership, user: @user, company: @company)
    create(:agent_credential, :kiro_cli, user: @user, company: @company,
           metadata: { "kiro_models" => [ { "model_id" => "auto" }, { "model_id" => "auto", "description" => "Auto" },
                                          { "model_id" => "claude-opus-5.5" } ] })

    models = membership.agent_models_for_props.first[:models]

    assert_equal %w[auto claude-opus-5.5], models.pluck(:model_id)
  end

  # AgentCredential validates agent_type against the registry, so a credential
  # for an unknown runtime only exists after that runtime is removed from it.
  test "agent_models_for_props gives no levels to the models of a runtime the registry no longer lists" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    membership = create(:company_membership, user: @user, company: @company)
    cred = create(:agent_credential, :kiro_cli, user: @user, company: @company)
    cred.update_column(:agent_type, "retired_cli")
    Rails.cache.write(cred.reload.models_cache_key, [ { model_id: "old-model", display_name: "Old model" } ])

    props = membership.agent_models_for_props

    assert_equal "retired_cli", props.first[:agent_type]
    assert_equal [ { model_id: "old-model", display_name: "Old model", description: nil, reasoning_effort_levels: [] } ],
                 props.first[:models]
  end

  test "agent_models_for_props reports a nil default model when none is pinned" do
    membership = create(:company_membership, user: @user, company: @company)
    create(:agent_credential, :claude_code, user: @user, company: @company)

    assert_nil membership.agent_models_for_props.first[:default_model]
  end

  # === cable disconnect on revoke ===

  test "revoking a membership disconnects the user's cable connections" do
    membership = create(:company_membership, user: @user, company: @company)

    assert_broadcast_on("action_cable/#{@user.to_gid_param}", type: "disconnect", reconnect: true) do
      assert membership.revoke!
    end
  end

  # === invitation token ===

  test "invitation token roundtrip" do
    membership = create(:company_membership, :invited, user: @user, company: @company)
    token = membership.generate_token_for(:invitation)

    assert_equal membership, CompanyMembership.find_by_token_for(:invitation, token)
  end

  test "invitation token is invalidated by a state change" do
    membership = create(:company_membership, :invited, user: @user, company: @company)
    token = membership.generate_token_for(:invitation)

    membership.accept!
    assert_nil CompanyMembership.find_by_token_for(:invitation, token)
  end

  test "a revoked-then-reinvited membership does not revalidate the old link" do
    membership = create(:company_membership, :invited, user: @user, company: @company, invited_at: 2.days.ago)
    old_token = membership.generate_token_for(:invitation)

    membership.revoke!
    membership.assign_attributes(invited_at: Time.current)
    membership.aasm(:state).fire(:reinvite)
    membership.save!

    assert_nil CompanyMembership.find_by_token_for(:invitation, old_token)
    assert_equal membership, CompanyMembership.find_by_token_for(:invitation, membership.generate_token_for(:invitation))
  end

  test "touching invited_at (re-send) invalidates the previously issued token" do
    membership = create(:company_membership, :invited, user: @user, company: @company, invited_at: 2.days.ago)
    old_token = membership.generate_token_for(:invitation)

    membership.update!(invited_at: Time.current)

    assert_nil CompanyMembership.find_by_token_for(:invitation, old_token)
  end

  test "invitation token expires after 7 days" do
    membership = create(:company_membership, :invited, user: @user, company: @company)
    token = membership.generate_token_for(:invitation)

    travel 8.days do
      assert_nil CompanyMembership.find_by_token_for(:invitation, token)
    end
  end

  test "a link generated late (the reminder's) still dies 7 days after the invitation was sent" do
    freeze_time
    membership = create(:company_membership, :invited, user: @user, company: @company, invited_at: 6.days.ago)
    reminder_token = membership.generate_token_for(:invitation)

    assert_equal membership, CompanyMembership.find_by_token_for(:invitation, reminder_token)

    travel 1.day do
      assert_nil CompanyMembership.find_by_token_for(:invitation, reminder_token)
    end
  end

  test "an invitation is expired once its link lifetime has passed since it was last sent" do
    freeze_time
    fresh = create(:company_membership, :invited, user: @user, company: @company, invited_at: 6.days.ago)
    stale = create(:company_membership, :invited, user: create(:user), company: @company, invited_at: 7.days.ago)
    unsent = create(:company_membership, :invited, user: create(:user), company: @company, invited_at: nil)
    accepted = create(:company_membership, user: create(:user), company: @company, invited_at: 30.days.ago)

    assert_equal [ false, true, false, false ], [ fresh, stale, unsent, accepted ].map(&:invitation_expired?)

    stale.update!(invited_at: Time.current)
    assert_equal false, stale.invitation_expired? # rubocop:disable Minitest/RefuteFalse
  end

  # === owned-project transfer on revocation ===
  # Project#owner_belongs_to_company requires an ACTIVE membership, so a revoked
  # owner leaves the project failing validation on any later save. Revocation
  # therefore either moves ownership or refuses.

  test "revoking an owner transfers their projects to the company's oldest active admin" do
    owner = create(:user, :employee, company: @company)
    newer_admin = create(:user, :admin, company: @company)
    newer_admin.company_memberships.sole.update!(accepted_at: 1.hour.ago)
    oldest_admin = create(:user, :admin, company: @company)
    oldest_admin.company_memberships.sole.update!(accepted_at: 3.days.ago)
    project = create(:project, company: @company, owner: owner)

    membership = owner.company_memberships.sole
    membership.aasm(:state).fire(:revoke)
    assert membership.save, membership.errors.full_messages.to_sentence

    assert_equal oldest_admin.id, project.reload.owner_id
    assert project.valid?
  end

  test "a company's owner inherits a leaving member's projects like any admin" do
    leaving = create(:user, :employee, company: @company)
    company_owner = create(:user, :owner, company: @company)
    project = create(:project, company: @company, owner: leaving)

    membership = leaving.company_memberships.sole
    membership.aasm(:state).fire(:revoke)
    assert membership.save, membership.errors.full_messages.to_sentence

    assert_equal company_owner.id, project.reload.owner_id
  end

  test "revoking an owner is refused when the company has no other active admin" do
    owner = create(:user, :employee, company: @company)
    create(:user, :employee, company: @company)
    project = create(:project, company: @company, owner: owner)

    membership = owner.company_memberships.sole
    membership.aasm(:state).fire(:revoke)

    assert_not membership.save
    assert_includes membership.errors[:base].to_sentence, "no other admin"
    assert_equal owner.id, project.reload.owner_id
    assert membership.reload.active?
  end

  test "revoking a member who owns nothing needs no heir" do
    member = create(:user, :employee, company: @company)

    membership = member.company_memberships.sole
    membership.aasm(:state).fire(:revoke)

    assert membership.save, membership.errors.full_messages.to_sentence
    assert membership.reload.revoked?
  end

  test "projects in OTHER companies are left alone when a membership is revoked" do
    other_company = create(:company)
    owner = create(:user, :employee, company: @company)
    create(:company_membership, user: owner, company: other_company)
    create(:user, :admin, company: @company)
    elsewhere = create(:project, company: other_company, owner: owner)

    membership = owner.company_memberships.find_by!(company: @company)
    membership.aasm(:state).fire(:revoke)
    assert membership.save, membership.errors.full_messages.to_sentence

    assert_equal owner.id, elsewhere.reload.owner_id
  end

  test "a private project stays with the member who leaves, with its triggers off" do
    owner = create(:user, :employee, company: @company)
    sandbox = create(:project, company: @company, owner: owner, visibility: "private")
    workflow = create(:workflow, scope: sandbox)
    trigger = create(:trigger_binding, project: sandbox, workflow: workflow, created_by: owner, event_type: "webhook.received")

    membership = owner.company_memberships.sole
    membership.aasm(:state).fire(:revoke)
    assert membership.save, membership.errors.full_messages.to_sentence

    assert_equal owner, sandbox.reload.owner
    assert_not trigger.reload.enabled?
    assert_not sandbox.accessible_by?(owner)
  end

  test "a project open to the company's owners goes to another owner, not to a more senior admin" do
    senior_admin = create(:user, :admin, company: @company)
    senior_admin.company_memberships.sole.update!(accepted_at: 3.days.ago)
    company_owner = create(:user, :owner, company: @company)
    company_owner.company_memberships.sole.update!(accepted_at: 1.hour.ago)
    member = create(:user, :employee, company: @company)
    hidden = create(:project, company: @company, owner: member, visibility: "company_owners")
    open_project = create(:project, company: @company, owner: member)

    membership = member.company_memberships.sole
    membership.aasm(:state).fire(:revoke)
    assert membership.save, membership.errors.full_messages.to_sentence

    assert_equal company_owner, hidden.reload.owner
    assert_equal senior_admin, open_project.reload.owner
    assert_not hidden.accessible_by?(senior_admin)
  end

  test "with no other owner in the company, a project open to its owners stays with the member who leaves" do
    admin = create(:user, :admin, company: @company)
    member = create(:user, :employee, company: @company)
    hidden = create(:project, company: @company, owner: member, visibility: "company_owners")
    workflow = create(:workflow, scope: hidden)
    trigger = create(:trigger_binding, project: hidden, workflow: workflow, created_by: member, event_type: "webhook.received")

    membership = member.company_memberships.sole
    membership.aasm(:state).fire(:revoke)
    assert membership.save, membership.errors.full_messages.to_sentence

    assert_equal member, hidden.reload.owner
    assert_not trigger.reload.enabled?
    assert_not hidden.accessible_by?(admin)
    assert_not hidden.accessible_by?(member)
  end

  test "revoke_with_handover lets nobody choose who takes a project open to the company's owners" do
    admin = create(:user, :admin, company: @company)
    create(:user, :owner, company: @company)
    member = create(:user, :employee, company: @company)
    hidden = create(:project, company: @company, owner: member, visibility: "company_owners", name: "Board pack")

    membership = member.company_memberships.sole
    assert_equal false, membership.revoke_with_handover(hidden.id => admin.id) # rubocop:disable Minitest/RefuteFalse

    assert membership.reload.active?
    assert_equal member, hidden.reload.owner
    assert_no_match(/Board pack/, membership.errors.full_messages.to_sentence)
  end

  test "revoke_with_handover never hands a private project over, whoever asks" do
    create(:user, :admin, company: @company)
    owner = create(:user, :employee, company: @company)
    colleague = create(:user, :employee, company: @company)
    sandbox = create(:project, company: @company, owner: owner, visibility: "private")

    membership = owner.company_memberships.sole
    assert_equal false, membership.revoke_with_handover(sandbox.id => colleague.id) # rubocop:disable Minitest/RefuteFalse
    assert membership.reload.active?
    assert_equal owner, sandbox.reload.owner
  end

  # === handover before revocation ===

  test "revoke_with_handover gives each project to its chosen member and the rest to the heir" do
    admin = create(:user, :admin, company: @company)
    owner = create(:user, :employee, company: @company)
    chosen = create(:user, :employee, company: @company)
    handed = create(:project, company: @company, owner: owner)
    left_out = create(:project, company: @company, owner: owner)
    handed.add_collaborator(chosen)

    membership = owner.company_memberships.sole
    assert membership.revoke_with_handover(handed.id => chosen.id), membership.errors.full_messages.to_sentence

    assert membership.reload.revoked?
    assert_equal chosen, handed.reload.owner
    assert_empty handed.collaborators, "neither the new owner nor the member who left stays a collaborator"
    assert_equal admin, left_out.reload.owner
  end

  test "revoke_with_handover changes nothing when a chosen member cannot own the project" do
    create(:user, :admin, company: @company)
    owner = create(:user, :employee, company: @company)
    viewer = create(:user, :viewer, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com")
    first = create(:project, company: @company, owner: owner, name: "First")
    second = create(:project, company: @company, owner: owner, name: "Second")
    employee = create(:user, :employee, company: @company)

    membership = owner.company_memberships.sole
    assert_equal false, membership.revoke_with_handover(first.id => employee.id, second.id => viewer.id) # rubocop:disable Minitest/RefuteFalse

    assert_match(/Second/, membership.errors[:base].to_sentence)
    assert membership.active?
    assert membership.reload.active?
    assert_equal owner, first.reload.owner, "the earlier handover is rolled back with the rest"
    assert_equal owner, second.reload.owner
  end

  test "revoke_with_handover refuses a project the member does not own" do
    create(:user, :admin, company: @company)
    member = create(:user, :employee, company: @company)
    someone_elses = create(:project, company: @company, owner: create(:user, :employee, company: @company))

    membership = member.company_memberships.sole
    assert_equal false, membership.revoke_with_handover(someone_elses.id => member.id) # rubocop:disable Minitest/RefuteFalse
    assert membership.reload.active?
  end

  test "handing every project over lets an owner go even with no other admin to inherit" do
    owner = create(:user, :employee, company: @company)
    colleague = create(:user, :employee, company: @company)
    project = create(:project, company: @company, owner: owner)

    membership = owner.company_memberships.sole
    assert membership.revoke_with_handover(project.id => colleague.id), membership.errors.full_messages.to_sentence
    assert_equal colleague, project.reload.owner
  end

  test "the heir who was already a collaborator does not end up both owner and collaborator" do
    admin = create(:user, :admin, company: @company)
    owner = create(:user, :employee, company: @company)
    project = create(:project, company: @company, owner: owner)
    project.add_collaborator(admin)

    membership = owner.company_memberships.sole
    membership.aasm(:state).fire(:revoke)
    assert membership.save, membership.errors.full_messages.to_sentence

    assert_equal admin, project.reload.owner
    assert_empty project.collaborators
  end

  # === skipping the agent step ===

  def membership_at_agent_step(role)
    create(:company_membership, role: role, user: create(:user), company: @company,
                                onboarding_state: "step2", position: "executive", preferred_agent_language: "en")
  end

  test "an admin or employee without an agent finishes onboarding by skipping, and the skip is recorded" do
    %w[admin employee].each do |role|
      membership = membership_at_agent_step(role)
      assert_not membership.can_complete_onboarding?

      assert membership.update(onboarding_state_event: "skip_agent_setup"), membership.errors.full_messages.to_sentence

      membership.reload
      assert_equal "completed", membership.onboarding_state, role
      assert membership.onboarding_completed_at.present?, role
      assert_equal membership.onboarding_completed_at, membership.agent_setup_skipped_at, role
      assert membership.needs_agent_setup?, role
    end
  end

  test "a viewer has no agent step to skip" do
    membership = membership_at_agent_step("viewer")

    assert_not membership.aasm(:onboarding_state).may_fire_event?(:skip_agent_setup)
    membership.update!(onboarding_state_event: "skip_agent_setup")
    assert_equal "step2", membership.reload.onboarding_state
    assert_nil membership.agent_setup_skipped_at
  end

  test "an admin who connected an agent finishes the normal way, not as a skip" do
    membership = membership_at_agent_step("admin")
    create(:agent_credential, user: membership.user, company: @company)

    assert_not membership.aasm(:onboarding_state).may_fire_event?(:skip_agent_setup)
    membership.update!(onboarding_state_event: "complete")

    assert_equal "completed", membership.reload.onboarding_state
    assert_nil membership.agent_setup_skipped_at
  end

  test "an admin cannot skip before answering the profile step" do
    membership = membership_at_agent_step("admin")
    membership.update!(position: nil)

    assert_not membership.aasm(:onboarding_state).may_fire_event?(:skip_agent_setup)
  end

  test "reopening onboarding clears a recorded skip" do
    membership = membership_at_agent_step("admin")
    membership.update!(onboarding_state_event: "skip_agent_setup")

    membership.aasm(:onboarding_state).fire(:reopen)
    membership.save!

    membership.reload
    assert_equal "step2", membership.onboarding_state
    assert_nil membership.onboarding_completed_at
    assert_nil membership.agent_setup_skipped_at
  end

  # === viewer promotion (flow-dev #2025) ===

  def onboarded_viewer(**attrs)
    create(:company_membership, :viewer, user: create(:user), company: @company,
                                         onboarding_state: "completed", onboarding_completed_at: 1.day.ago,
                                         position: "engineering", preferred_agent_language: "en", **attrs)
  end

  test "promoting an onboarded viewer to employee reopens onboarding at the agent step" do
    membership = onboarded_viewer

    assert membership.update(role: "employee"), membership.errors.full_messages.to_sentence

    membership.reload
    assert_equal "step2", membership.onboarding_state
    assert_nil membership.onboarding_completed_at
    assert_not membership.can_complete_onboarding?
  end

  test "promotion reopens onboarding even when the member already has a credential in this company" do
    membership = onboarded_viewer
    create(:agent_credential, user: membership.user, company: @company)

    membership.update!(role: "employee")

    assert_equal "step2", membership.reload.onboarding_state
    assert membership.can_complete_onboarding?
  end

  test "a credential in another company does not let a promoted member complete onboarding" do
    membership = onboarded_viewer
    other = create(:company_membership, user: membership.user)
    create(:agent_credential, user: membership.user, company: other.company)

    membership.update!(role: "employee")

    assert_not membership.reload.can_complete_onboarding?
    assert_not membership.aasm(:onboarding_state).may_fire_event?(:complete)
  end

  test "a viewer promoted before finishing onboarding keeps their step" do
    membership = create(:company_membership, :viewer, user: create(:user), company: @company, onboarding_state: "step1")

    membership.update!(role: "employee")

    assert_equal "step1", membership.reload.onboarding_state
  end

  test "switching between employee and admin leaves onboarding completed" do
    create(:company_membership, :admin, user: create(:user), company: @company)
    membership = create(:company_membership, user: create(:user), company: @company,
                                             onboarding_state: "completed", onboarding_completed_at: 1.day.ago)

    membership.update!(role: "admin")
    membership.update!(role: "employee")

    assert_equal "completed", membership.reload.onboarding_state
    assert membership.onboarding_completed_at.present?
  end

  test "a viewer cannot become admin in one step" do
    membership = onboarded_viewer

    assert_not membership.update(role: "admin")
    assert_includes membership.errors[:role], "of a viewer can only change to Employee"
    assert_equal "viewer", membership.reload.role
  end

  test "only an active viewer can be promoted" do
    %i[invited suspended].each do |state|
      membership = create(:company_membership, :viewer, state, user: create(:user), company: @company)

      assert_not membership.update(role: "employee"), "#{state} viewer must not be promotable"
      assert_includes membership.errors[:base], "Only an active viewer can be promoted"
    end
  end

  test "re-inviting a revoked viewer as employee is allowed and still reopens onboarding" do
    membership = onboarded_viewer(state: "revoked")

    membership.assign_attributes(role: "employee", invited_at: Time.current)
    membership.aasm(:state).fire(:reinvite)

    assert membership.save, membership.errors.full_messages.to_sentence
    assert_equal "step2", membership.reload.onboarding_state
  end

  test "not_revoked leaves out revoked memberships" do
    kept = [ :invited, :suspended, nil ].map { |state| create(:company_membership, *state, user: create(:user), company: @company) }
    revoked = create(:company_membership, :revoked, user: create(:user), company: @company)
    scope = @company.company_memberships

    assert_equal kept.map(&:id).sort, scope.not_revoked.pluck(:id).sort
    assert_not_includes scope.not_revoked, revoked
  end

  test "not_active is everything but an active membership" do
    active = create(:company_membership, user: create(:user), company: @company)
    invited = create(:company_membership, :invited, user: create(:user), company: @company)

    assert_not_includes @company.company_memberships.not_active, active
    assert_includes @company.company_memberships.not_active, invited
  end

  # === product tour (docs/design/product-tour.md) ===

  test "getting started is pending once onboarding is done and until the role's tour is finished" do
    employee = create(:company_membership, user: create(:user), company: @company)
    assert_not employee.getting_started_pending?

    employee.update!(onboarding_state: "completed", onboarding_completed_at: Time.current)
    assert employee.getting_started_pending?
    assert_equal "a", employee.product_tour_variant

    employee.finish_product_tour!("b")
    assert employee.reload.getting_started_pending?

    employee.finish_product_tour!("a")
    assert_not employee.reload.getting_started_pending?
  end

  test "a viewer's getting started is pending until tour B is finished" do
    viewer = onboarded_viewer

    assert_equal "b", viewer.product_tour_variant
    assert viewer.getting_started_pending?

    viewer.finish_product_tour!("b")
    assert_not viewer.reload.getting_started_pending?
  end

  test "a viewer who finished tour B and is promoted gets getting started again once onboarded" do
    membership = onboarded_viewer(product_tour_b_finished_at: 1.hour.ago)
    create(:agent_credential, user: membership.user, company: @company)
    membership.update!(role: "employee")
    assert_not membership.getting_started_pending?, "still in onboarding"

    membership.update!(onboarding_state: "completed", onboarding_completed_at: Time.current)

    assert membership.getting_started_pending?
    assert_equal "a", membership.product_tour_variant
  end

  test "finishing a tour twice keeps the first time, and an unknown tour is refused" do
    membership = onboarded_viewer
    travel_to(2.days.ago) { membership.finish_product_tour!("b") }
    first = membership.reload.product_tour_b_finished_at

    membership.finish_product_tour!("b")

    assert_equal first, membership.reload.product_tour_b_finished_at
    assert_raises(ArgumentError) { membership.finish_product_tour!("c") }
  end
end
