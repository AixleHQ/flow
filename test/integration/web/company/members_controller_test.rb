# frozen_string_literal: true

require "test_helper"

class Web::Company::MembersControllerTest < ActionDispatch::IntegrationTest
  include ActionMailer::TestHelper

  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@user)
  end

  test "index renders members page" do
    get company_members_path
    assert_inertia_page "Company/Members/Index"
  end

  test "create redirects on success" do
    post company_members_path, params: {
      user: { email: "newmember@example.com", name: "New Member", role: "employee" }
    }
    assert_response :redirect
  end

  test "create invites the person onto the picked projects of this company only" do
    picked = create(:project, company: @company, owner: @user)
    other_company = create(:company)
    foreign = create(:project, company: other_company, owner: create(:user, :admin, company: other_company))

    post company_members_path, params: {
      user: { email: "jane@example.com", name: "Jane", role: "employee", project_ids: [ picked.id, foreign.id ] }
    }

    assert_redirected_to company_members_path
    invitee = User.find_by!(email: "jane@example.com")
    assert @company.company_memberships.find_by!(user: invitee).invited?
    assert_equal [ picked ], invitee.collaborated_projects.to_a
  end

  test "index offers an admin the company's projects to invite into, archived ones left out" do
    live = create(:project, company: @company, owner: @user, name: "Mobile App")
    create(:project, company: @company, owner: @user, name: "Old Site", state: :archived)

    get company_members_path

    assert_equal [ { "id" => live.id, "name" => "Mobile App" } ], inertia.props[:inviteProjects]
  end

  test "index offers no projects to invite into to someone who cannot invite" do
    create(:project, company: @company, owner: @user)
    employee = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(employee)

    get company_members_path

    assert_empty inertia.props[:inviteProjects]
  end

  test "update redirects on success" do
    member = create(:user, company: @company)

    patch company_member_path(member), params: {
      user: { role: "admin" }
    }
    assert_response :redirect
  end

  # An admin who could make or unmake owners could take the billing and the way
  # in for themselves; the owners are the owners' to change.
  test "an admin cannot make anyone an owner, by invitation or by a role change" do
    member = create(:user, company: @company)

    post company_members_path, params: { user: { email: "boss@example.com", name: "Boss", role: "owner" } }
    assert_equal "You are not authorized to perform this action.", flash[:alert]
    assert_not User.exists?(email: "boss@example.com")

    patch company_member_path(member), params: { user: { role: "owner" } }
    assert_equal "You are not authorized to perform this action.", flash[:alert]
    assert_equal "employee", @company.company_memberships.find_by!(user: member).role
  end

  test "an admin cannot change, suspend or remove an owner" do
    owner = create(:user, :owner, company: @company)
    membership = @company.company_memberships.find_by!(user: owner)

    patch company_member_path(owner), params: { user: { role: "admin" } }
    assert_equal "You are not authorized to perform this action.", flash[:alert]

    patch company_member_path(owner), params: { user: { state_event: "suspend" } }
    assert_equal "You are not authorized to perform this action.", flash[:alert]

    delete company_member_path(owner)
    assert_equal "You are not authorized to perform this action.", flash[:alert]

    assert membership.reload.active?
    assert membership.owner?
  end

  test "an owner makes an admin an owner, and an owner an admin again" do
    owner = create(:user, :owner, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(owner)
    membership = @company.company_memberships.find_by!(user: @user)

    patch company_member_path(@user), params: { user: { role: "owner" } }
    assert_redirected_to company_members_path
    assert_equal "owner", membership.reload.role

    patch company_member_path(@user), params: { user: { role: "admin" } }
    assert_equal "admin", membership.reload.role
  end

  test "an owner invites another owner" do
    owner = create(:user, :owner, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(owner)

    post company_members_path, params: { user: { email: "boss@#{@company.email_domain}", name: "Boss", role: "owner" } }

    invited = User.find_by!(email: "boss@#{@company.email_domain}")
    membership = @company.company_memberships.find_by!(user: invited)
    assert membership.invited?
    assert membership.owner?
  end

  test "destroy redirects" do
    member = create(:user, company: @company)

    delete company_member_path(member)
    assert_response :redirect
  end

  # Regression (originally #379): removing a member who owns projects used to
  # raise a 500, because projects.owner_id is NOT NULL and the destroy nullified
  # it. Removal now revokes the MEMBERSHIP and never touches the User row, so
  # that FK can't be violated — but Project#owner_belongs_to_company requires an
  # ACTIVE membership, so ownership has to move or the project becomes unsaveable.
  test "destroy revokes the membership and transfers the member's projects to an admin" do
    member = create(:user, company: @company)
    project = create(:project, company: @company, owner: member)

    assert_difference -> { @company.users.count }, -1 do
      delete company_member_path(member)
    end

    assert_response :redirect
    assert User.exists?(member.id), "the user row must survive; only the membership is revoked"
    assert_equal "revoked", @company.company_memberships.find_by(user_id: member.id).state
    # @user is the acting admin and the company's only other admin.
    assert_equal @user.id, project.reload.owner_id
    assert project.valid?, "transferred project must satisfy owner_belongs_to_company"
  end

  test "destroy hands each project to the member chosen for it before revoking" do
    member = create(:user, company: @company)
    colleague = create(:user, :employee, company: @company)
    project = create(:project, company: @company, owner: member)

    delete company_member_path(member), params: { handover: [ { project_id: project.id, user_id: colleague.id } ] }

    assert_response :redirect
    assert_equal "Member removed", flash[:notice]
    assert_equal colleague, project.reload.owner
    assert_equal "revoked", @company.company_memberships.find_by(user_id: member.id).state
  end

  test "destroy keeps the member when a chosen heir is refused" do
    member = create(:user, company: @company)
    viewer = create(:user, :viewer, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com")
    project = create(:project, company: @company, owner: member)

    delete company_member_path(member), params: { handover: [ { project_id: project.id, user_id: viewer.id } ] }

    assert_predicate session["inertia_errors"][:base], :present?
    assert_equal member, project.reload.owner
    assert_equal "active", @company.company_memberships.find_by(user_id: member.id).state
  end

  test "index gives an admin the projects and candidates the removal dialog needs" do
    member = create(:user, :employee, company: @company)
    project = create(:project, company: @company, owner: member)

    get company_members_path

    handover = inertia.props[:projectHandover]
    row = handover[:projects].find { |p| p[:id] == project.id }
    assert_equal member.id, row[:ownerId]
    assert_includes handover[:candidates].pluck(:id), member.id
    assert_equal [ @user.id ], handover[:heirIds]
  end

  # The no-heir branch is NOT reachable here: destroy? requires an admin of this
  # company and not_self?, so the acting admin is always a valid heir. It is
  # covered at the model level (CompanyMembershipTest), which is where a company
  # with no active admin can actually be constructed.

  test "invite as viewer with mismatched email domain succeeds" do
    assert_difference -> { @company.company_memberships.with_role(:viewer).count }, 1 do
      post company_members_path, params: {
        user: { email: "client@totally-different-domain.com", name: "External Client", role: "viewer" }
      }
    end
    assert_response :redirect
    # company.users is scoped to ACTIVE memberships — look the invitee up globally.
    invited = User.find_by!(email: "client@totally-different-domain.com")
    assert @company.company_memberships.find_by(user: invited).viewer?
  end

  test "update to viewer succeeds" do
    member = create(:user, :employee, company: @company)
    patch company_member_path(member), params: { user: { role: "viewer" } }
    assert_response :redirect
    assert @company.company_memberships.find_by(user: member).viewer?
  end

  test "promoting a viewer sends them back through onboarding until they connect a CLI here" do
    viewer = create(:user, :viewer, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)

    assert_enqueued_emails 1 do
      patch company_member_path(viewer), params: { user: { role: "employee" } }
    end
    assert_redirected_to company_members_path
    assert_equal "Role updated. They must connect a CLI to finish onboarding.", flash[:notice]
    membership = @company.company_memberships.find_by!(user: viewer)
    assert membership.employee?
    assert_equal "step2", membership.onboarding_state

    delete logout_path
    sign_in_as(viewer)
    get company_projects_path
    assert_redirected_to onboarding_path

    patch onboarding_path, params: { onboarding: { onboarding_state_event: "complete" } }
    assert_equal "step2", membership.reload.onboarding_state

    create(:agent_credential, user: viewer, company: @company)
    patch onboarding_path, params: { onboarding: { onboarding_state_event: "complete" } }
    assert_equal "completed", membership.reload.onboarding_state
  end

  test "promoting a viewer straight to admin is rejected" do
    viewer = create(:user, :viewer, company: @company)

    patch company_member_path(viewer), params: { user: { role: "admin" } }

    assert_redirected_to company_members_path
    assert @company.company_memberships.find_by!(user: viewer).viewer?
  end

  test "index supports searching members by name/email (ransack over memberships)" do
    create(:user, :employee, company: @company, name: "Findable Fred")
    create(:user, :employee, company: @company, name: "Other Olga")

    get company_members_path, params: { q: { user_name_or_user_email_cont: "Findable" } }
    names = inertia.props[:users].map { |u| u[:name] }
    assert_includes names, "Findable Fred"
    assert_not_includes names, "Other Olga"
  end

  # === graceful state handling (no 500s) ===

  test "update with a state event invalid for the current state reports an error instead of raising" do
    member = create(:user, :employee, company: @company, membership_state: "invited")

    patch company_member_path(member), params: { user: { state_event: "suspend" } }

    assert_redirected_to company_members_path
    assert @company.company_memberships.find_by(user: member).invited?
  end

  test "update and destroy 404 on a revoked membership" do
    member = create(:user, :employee, company: @company)
    @company.company_memberships.find_by!(user: member).revoke!

    patch company_member_path(member), params: { user: { role: "admin" } }
    assert_response :not_found

    delete company_member_path(member)
    assert_response :not_found
  end

  test "concurrent invite of the same new email reports 'already invited' instead of 500" do
    # The race the DB unique index catches: no row exists at find time, but the
    # INSERT loses. Single-threaded, the only way to reach the controller's
    # RecordNotUnique rescue is to make the collaborator's save raise — stubbed
    # on one real instance, not any_instance (testing doctrine R6).
    racing_user = User.new(email: "race@example.com", name: "Race")
    racing_user.stubs(:save).raises(ActiveRecord::RecordNotUnique.new("duplicate key"))
    User.stubs(:find_or_initialize_by).returns(racing_user)

    post company_members_path, params: {
      user: { email: "race@example.com", name: "Race", role: "employee" }
    }

    assert_redirected_to company_members_path
  end

  test "inviting a super admin's email is rejected with a form error" do
    super_admin = create(:user, :super_admin)

    assert_no_difference -> { CompanyMembership.count } do
      post company_members_path, params: { user: { email: super_admin.email, name: "SA" } }
    end
    assert_redirected_to company_members_path
  end

  # === invite edge branches + email enqueueing ===

  test "inviting an existing user from another company creates an invited membership and enqueues the email" do
    other_company = create(:company)
    existing = create(:user, :employee, :onboarding_completed, company: other_company)

    assert_difference -> { @company.company_memberships.count }, 1 do
      assert_enqueued_emails 1 do
        post company_members_path, params: { user: { email: existing.email, role: "employee" } }
      end
    end

    assert_redirected_to company_members_path
    membership = @company.company_memberships.find_by!(user: existing)
    assert membership.invited?
    assert_equal @user, membership.invited_by
    # The other company's membership is untouched — the user now has two.
    assert_equal 2, existing.company_memberships.count
  end

  test "inviting an already-invited member takes the resend path: fresh email, invited_at touched, no new row" do
    member = create(:user, company: @company, membership_state: "invited")
    membership = @company.company_memberships.find_by!(user: member)
    membership.update!(invited_at: 2.days.ago)

    assert_no_difference -> { CompanyMembership.count } do
      assert_enqueued_email_with MembershipMailer, :invitation, args: [ membership ] do
        post company_members_path, params: { user: { email: member.email } }
      end
    end

    assert_redirected_to company_members_path
    assert_operator membership.reload.invited_at, :>, 1.minute.ago
  end

  test "resend on an ACTIVE membership is rejected and sends nothing" do
    member = create(:user, :employee, company: @company)

    assert_no_enqueued_emails do
      post resend_company_member_path(member)
    end

    assert_redirected_to company_members_path
    assert_equal "Only pending invitations can be re-sent", flash[:alert]
  end

  test "re-inviting a revoked member fires the reinvite event and enqueues a fresh invitation email" do
    member = create(:user, :employee, company: @company)
    membership = @company.company_memberships.find_by!(user: member)
    membership.revoke!

    assert_no_difference -> { CompanyMembership.count } do
      assert_enqueued_email_with MembershipMailer, :invitation, args: [ membership ] do
        post company_members_path, params: { user: { email: member.email, role: "viewer" } }
      end
    end

    assert membership.reload.invited?
    assert_equal @user, membership.invited_by
  end

  test "inviting an existing ACTIVE member reports a form error and sends nothing" do
    member = create(:user, :employee, company: @company)

    assert_no_difference -> { CompanyMembership.count } do
      assert_no_enqueued_emails do
        post company_members_path, params: { user: { email: member.email } }
      end
    end

    assert_redirected_to company_members_path
  end

  # === re-invite / resend token semantics ===

  test "re-inviting a revoked member goes through the reinvite event and kills old links" do
    member = create(:user, :employee, company: @company)
    membership = @company.company_memberships.find_by!(user: member)
    membership.update!(invited_at: 2.days.ago)
    old_token = membership.generate_token_for(:invitation)
    membership.revoke!

    post company_members_path, params: { user: { email: member.email, role: "viewer" } }

    assert_redirected_to company_members_path
    membership.reload
    assert membership.invited?
    assert membership.viewer?
    assert_nil membership.accepted_at
    assert_nil CompanyMembership.find_by_token_for(:invitation, old_token)
  end

  test "resend rotates invited_at so the previously mailed link stops working" do
    member = create(:user, company: @company, membership_state: "invited")
    membership = @company.company_memberships.find_by!(user: member)
    membership.update!(invited_at: 2.days.ago)
    old_token = membership.generate_token_for(:invitation)

    post resend_company_member_path(member)

    assert_redirected_to company_members_path
    assert_operator membership.reload.invited_at, :>, 1.minute.ago
    assert_nil CompanyMembership.find_by_token_for(:invitation, old_token)
  end
end
