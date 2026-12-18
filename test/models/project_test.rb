# frozen_string_literal: true

require "test_helper"

class ProjectTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @project_owner = create(:user, :employee, :onboarding_completed, company: @company)
    @project = create(:project, company: @company, owner: @project_owner)
  end

  test "a name with no Latin letters or digits still gets a slug, unique within the company" do
    first = create(:project, company: @company, owner: @project_owner, name: "Проект")
    second = create(:project, company: @company, owner: @project_owner, name: "Задачи")

    assert_equal %w[project project-1], [ first.slug, second.slug ]
  end

  test "underscores in a name become hyphens in its slug" do
    assert_equal "support-desk-v2", create(:project, company: @company, owner: @project_owner, name: "_Support_desk v2").slug
  end

  test "accessible_by? is true for owner" do
    assert @project.accessible_by?(@project_owner)
  end

  test "accessible_by? is true for collaborator" do
    collaborator = create(:user, :employee, :onboarding_completed, company: @company)
    @project.add_collaborator(collaborator)
    assert @project.accessible_by?(collaborator)
  end

  test "visibility decides which company roles reach a project besides its owner and members" do
    admin = create(:user, :admin, company: @company)
    company_owner = create(:user, :owner, company: @company)
    collaborator = create(:user, :employee, company: @company)
    bystander = create(:user, :employee, company: @company)
    @project.add_collaborator(collaborator)

    reach = lambda do
      [ @project_owner, collaborator, admin, company_owner, bystander ].map { |user| @project.reload.accessible_by?(user) }
    end
    listed = lambda do
      [ @project_owner, collaborator, admin, company_owner, bystander ].map { |user| Project.for_user(user).include?(@project) }
    end

    assert_equal [ true, true, true, true, false ], reach.call
    assert_equal reach.call, listed.call

    @project.update!(visibility: "company_owners")
    assert_equal [ true, true, false, true, false ], reach.call
    assert_equal reach.call, listed.call
    assert_equal [ collaborator.id, company_owner.id, @project_owner.id ].to_set,
                 @project.accessible_user_ids([ admin, company_owner, collaborator, @project_owner, bystander ].map(&:id))

    @project.remove_collaborator(collaborator)
    @project.update!(visibility: "private")
    assert_equal [ true, false, false, false, false ], reach.call
    assert_equal reach.call, listed.call
  end

  test "a project hidden from someone is named for its owner in company-wide lists" do
    admin = create(:user, :admin, company: @company)
    @project_owner.update!(name: "Kim Lee")
    @project.update!(name: "Sandbox", visibility: "private")

    assert_includes Project.hidden_from(admin), @project
    assert_not_includes Project.hidden_from(@project_owner), @project
    assert_equal "Private project · Kim Lee", @project.name_for(admin)
    assert_equal "Sandbox", @project.name_for(@project_owner)

    @project.update!(visibility: "company_admins")
    assert_not_includes Project.hidden_from(create(:user, :employee, company: @company)), @project
  end

  test "a private project takes no members, and a project with members cannot become private" do
    colleague = create(:user, :employee, company: @company)
    @project.add_collaborator(colleague)

    assert_not @project.update(visibility: "private")
    assert_match(/Remove them first/, @project.errors[:visibility].to_sentence)

    @project.remove_collaborator(colleague)
    @project.update!(visibility: "private")
    error = assert_raises(ActiveRecord::RecordInvalid) { @project.add_collaborator(colleague) }
    assert_match(/private project has no members/, error.message)
  end

  test "a private project handed to someone else does not keep its previous owner on" do
    colleague = create(:user, :employee, company: @company)
    @project.update!(visibility: "private")

    assert @project.transfer_ownership_to(colleague), @project.errors.full_messages.to_sentence

    assert_equal colleague, @project.reload.owner
    assert_empty @project.project_collaborators
    assert_not @project.accessible_by?(@project_owner)
  end

  test "a private project stays valid once its owner has left the company" do
    create(:user, :admin, company: @company)
    @project.update!(visibility: "private")
    @company.company_memberships.find_by!(user: @project_owner).revoke!

    assert @project.reload.update(description: "kept"), @project.errors.full_messages.to_sentence
    assert_equal @project_owner, @project.owner
  end

  test "an invitee can be put on the project ahead, and reaches it only once they accept" do
    invitee = create(:user, :employee, company: @company, membership_state: "invited")

    @project.add_collaborator(invitee)

    assert_not @project.accessible_by?(invitee)
    assert_not_includes Project.for_user(invitee), @project
    assert_includes @project.member_users, invitee
    assert_not_includes @project.joined_member_users, invitee
    assert_not_includes @project.assignable_users, invitee

    invitee.company_memberships.find_by!(company: @company).accept!

    assert @project.accessible_by?(invitee)
    assert_includes Project.for_user(invitee), @project
    assert_includes @project.joined_member_users, invitee
  end

  test "a suspended or revoked member cannot be put on the project" do
    suspended = create(:user, :employee, company: @company, membership_state: "suspended")
    revoked = create(:user, :employee, company: @company, membership_state: "revoked")

    [ suspended, revoked ].each do |user|
      collaborator = @project.project_collaborators.new(user: user)
      assert_not collaborator.valid?
      assert_includes collaborator.errors[:user], "must belong to the same company as the project"
    end
  end

  test "accessible_by? is true for company admin who is not owner or collaborator" do
    admin = create(:user, :admin, :onboarding_completed, company: @company)
    assert_not_equal @project.owner_id, admin.id
    assert @project.accessible_by?(admin)
  end

  test "accessible_by? is false for employee who is not owner or collaborator" do
    stranger = create(:user, :employee, :onboarding_completed, company: @company)
    assert_not @project.accessible_by?(stranger)
  end

  test "accessible_by? is false for admin of another company" do
    other_company = create(:company)
    foreign_admin = create(:user, :admin, :onboarding_completed, company: other_company)
    assert_not @project.accessible_by?(foreign_admin)
  end

  test "accessible_user_ids admits whom accessible_by? admits, in constant queries" do
    collaborator = create(:user, :employee, :onboarding_completed, company: @company)
    @project.add_collaborator(collaborator)
    revoked = create(:user, :employee, :onboarding_completed, company: @company)
    @project.add_collaborator(revoked)
    revoked.company_memberships.find_by(company: @company).revoke!
    admin = create(:user, :admin, :onboarding_completed, company: @company)
    stranger = create(:user, :employee, :onboarding_completed, company: @company)
    foreign_admin = create(:user, :admin, :onboarding_completed, company: create(:company))
    users = [ @project_owner, collaborator, revoked, admin, stranger, foreign_admin ]

    accessible = assert_queries_count(2) { @project.accessible_user_ids(users.map(&:id)) }

    assert_equal [ @project_owner, collaborator, admin ].map(&:id).to_set, accessible
    assert_equal users.select { |user| @project.accessible_by?(user) }.map(&:id).to_set, accessible
  end

  test "assignable_users is the members accessible_by? admits, owner first, in constant queries" do
    collaborators = create_list(:user, 3, :employee, :onboarding_completed, company: @company)
    collaborators.each { |user| @project.add_collaborator(user) }
    revoked = collaborators.last
    revoked.company_memberships.find_by(company: @company).revoke!
    create(:user, :admin, :onboarding_completed, company: @company)

    expected = @project.member_users.select { |user| @project.accessible_by?(user) }

    @project.reload
    assignable = assert_queries_count(2) { @project.assignable_users.to_a }
    assert_equal @project_owner, assignable.first
    assert_equal [ @project_owner, *collaborators.first(2) ].to_set, assignable.to_set
    assert_equal expected.to_set, assignable.to_set
  end

  test "admin? is true for the owner" do
    assert @project.admin?(@project_owner)
  end

  test "admin? is false for a collaborator" do
    collaborator = create(:user, :employee, :onboarding_completed, company: @company)
    @project.add_collaborator(collaborator)
    assert_not @project.admin?(collaborator)
  end

  test "admin? is false for a company admin who is not the owner (owner-only)" do
    admin = create(:user, :admin, :onboarding_completed, company: @company)
    assert_not_equal @project.owner_id, admin.id
    assert_not @project.admin?(admin)
  end

  # favorites_first_for is an ORDER BY prefix: `.order(:name)` still decides the
  # order inside each group, so a favorited "Zeta" leads an alphabetical list.
  test "favorites_first_for puts the user's favorites ahead of the chained ordering" do
    trio = create_named_projects("Alpha", "Middle", "Zeta")
    create(:project_favorite, user: @project_owner, project: trio.fetch("Zeta"))

    assert_equal %w[Zeta Alpha Middle], named_projects.favorites_first_for(@project_owner).order(:name).pluck(:name)
  end

  test "favorites_first_for is per user: one user's star does not reorder another list" do
    trio = create_named_projects("Alpha", "Middle", "Zeta")
    other = create(:user, :employee, :onboarding_completed, company: @company)
    create(:project_favorite, user: @project_owner, project: trio.fetch("Zeta"))

    assert_equal %w[Zeta Alpha Middle], named_projects.favorites_first_for(@project_owner).order(:name).pluck(:name)
    assert_equal %w[Alpha Middle Zeta], named_projects.favorites_first_for(other).order(:name).pluck(:name)
  end

  test "favorites_first_for keeps the chained ordering when nothing is favorited" do
    create_named_projects("Alpha", "Middle", "Zeta")

    assert_equal named_projects.order(:name).pluck(:name),
                 named_projects.favorites_first_for(@project_owner).order(:name).pluck(:name)
  end

  # Regression for PALAD-AI-RAILS-2T: project-scoped integrations must be
  # destroyed with the project, otherwise the FK on integrations.project_id blocks deletion.
  test "destroy! succeeds when the project has integrations" do
    create(:integration, company: @company, project: @project, connected_by: @project_owner)

    assert_difference -> { Project.count } => -1,
                      -> { Integration.count } => -1 do
      assert_nothing_raised { @project.destroy! }
    end
  end

  # Regression for PALAD-AI-RAILS-2M: columns must be destroyed before workflows so
  # ColumnWorkflowBindings (and column_transitions) are cleared first.
  test "destroy! succeeds when a workflow is bound to a column shared by two boards" do
    board = create(:board, project: @project)
    other_board = create(:board, project: @project)
    column = create(:board_column, board: board)
    other_board.place!(column)
    create(:board_column, project: @project, name: "Icebox")
    workflow = create(:workflow, scope: @project)
    binding = ColumnWorkflowBinding.create!(board_column: column, workflow: workflow, trigger_mode: :manual)
    task = create(:board_task, board_column: column)
    create(:board_task, board_column: column, archived_at: 1.day.ago)
    BoardVisit.record!(@project_owner, board)
    run = create(:workflow_run, workflow: workflow, project: @project, user: @project_owner, board_task: task)
    ColumnTransition.create!(
      board_task: task, from_column: nil, to_column: column,
      actor: @project_owner, actor_type: :human, workflow_run: run
    )

    assert_difference -> { Project.count } => -1,
                      -> { Board.count } => -2,
                      -> { BoardColumn.count } => -2,
                      -> { BoardColumnPlacement.count } => -2,
                      -> { BoardTask.count } => -2,
                      -> { BoardVisit.count } => -1,
                      -> { ColumnWorkflowBinding.count } => -1,
                      -> { Workflow.unscoped.where(id: workflow.id).count } => -1,
                      -> { WorkflowRun.where(id: run.id).count } => -1 do
      assert_nothing_raised { @project.destroy! }
    end

    assert_nil ColumnWorkflowBinding.find_by(id: binding.id)
    assert_nil Workflow.unscoped.find_by(id: workflow.id)
  end

  test "destroy! detaches the project's sessions and marks them for the purge, and no one else's" do
    ended = create(:terminal_session, :agent_session, :collected, user: @project_owner, project: @project)
    other_project = create(:project, company: @company, owner: @project_owner)
    elsewhere = create(:terminal_session, :agent_session, :collected, user: @project_owner, project: other_project)
    login = create(:terminal_session, :auth_setup, user: @project_owner, company: @company)

    @project.destroy!

    ended.reload
    assert_nil ended.project_id
    assert ended.purge_requested_at
    assert_equal "finished", ended.state
    assert_nil elsewhere.reload.purge_requested_at
    assert_nil login.reload.purge_requested_at
  end

  test "destroy! succeeds while a session runs, and cancels it" do
    mock_temporal_start
    create(:agent_credential, user: @project_owner, company: @company, agent_type: "claude_code")
    session = SessionService.create_and_start(user: @project_owner, project: @project,
                                              session_type: "agent_session", agent_type: "claude_code")

    TemporalService.expects(:cancel_workflow).with(session.workflow_id).once

    assert_nothing_raised { @project.destroy! }

    session.reload
    assert_not Project.exists?(@project.id)
    assert_equal "cancelled", session.state
    assert_match(/Project deleted/, session.error_message)
    assert session.purge_requested_at
  end

  # == ownership transfer ==

  test "transfer to a collaborator swaps the two: new owner loses the collaborator row, old owner gains one" do
    collaborator = create(:user, :employee, company: @company)
    @project.add_collaborator(collaborator)

    assert @project.transfer_ownership_to(collaborator), @project.errors.full_messages.to_sentence

    @project.reload
    assert_equal collaborator, @project.owner
    assert_equal [ @project_owner ], @project.collaborators.to_a
    assert @project.accessible_by?(@project_owner)
    assert_not @project.admin?(@project_owner)
  end

  test "transfer to a company member not on the project needs no collaborator step" do
    newcomer = create(:user, :employee, company: @company)

    assert @project.transfer_ownership_to(newcomer)

    @project.reload
    assert_equal newcomer, @project.owner
    assert_equal [ @project_owner ], @project.collaborators.to_a
  end

  test "transfer to a company admin is allowed" do
    admin = create(:user, :admin, company: @company)

    assert @project.transfer_ownership_to(admin)
    assert_equal admin, @project.reload.owner
  end

  test "transfer refuses a viewer, another company's user, a revoked member and the current owner" do
    viewer = create(:user, :viewer, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com")
    @project.add_collaborator(viewer)
    refused = {
      viewer: viewer,
      foreign: create(:user, :admin, company: create(:company)),
      revoked: create(:user, :employee, company: @company, membership_state: "revoked"),
      owner: @project_owner,
      nobody: nil
    }

    refused.each do |label, user|
      assert_equal false, @project.transfer_ownership_to(user), "#{label} must be refused" # rubocop:disable Minitest/RefuteFalse
      assert_includes @project.errors.attribute_names, :owner, label.to_s
      @project.errors.clear
    end

    @project.reload
    assert_equal @project_owner, @project.owner
    assert_equal [ viewer ], @project.collaborators.to_a
  end

  test "ownership_candidates are active non-viewer members other than the owner" do
    employee = create(:user, :employee, company: @company)
    admin = create(:user, :admin, company: @company)
    create(:user, :viewer, company: @company, email: "client-#{SecureRandom.hex(3)}@external.com")
    create(:user, :employee, company: @company, membership_state: "revoked")
    create(:user, :employee, company: create(:company))

    assert_equal [ admin, employee ].sort_by(&:id), @project.ownership_candidates.order(:id).to_a
  end

  test "for_user_in_company lists the company's projects the person can reach" do
    other_owner = create(:user, :employee, :onboarding_completed, company: @company)
    create(:project, company: @company, owner: other_owner)
    other_company = create(:company)
    create(:project, company: other_company, owner: create(:user, :employee, :onboarding_completed, company: other_company))

    assert_equal [ @project ], Project.for_user_in_company(@project_owner, @company).to_a
    assert_empty Project.for_user_in_company(@project_owner, other_company)
  end

  private

  def create_named_projects(*names)
    names.index_with { |name| create(:project, name: name, company: @company, owner: @project_owner) }
  end

  # Only the projects a favorites test created, so the setup project's
  # sequence-generated name cannot land between them alphabetically.
  def named_projects
    @company.projects.where(name: %w[Alpha Middle Zeta])
  end
end
