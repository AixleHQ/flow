# frozen_string_literal: true

require "test_helper"

class ProjectVisibilityChangeTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @owner = create(:user, :employee, company: @company, name: "Dana Owner")
    @admin = create(:user, :admin, company: @company, name: "Ada Admin")
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project)
  end

  test "tightening the visibility takes the project away from the admins it now shuts out" do
    team = create(:project_team, project: @project)
    create(:project_team_member, project_team: team, user: @admin)
    create(:project_team_member, project_team: team, user: @owner)
    trigger = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @admin, event_type: "webhook.received")
    own_trigger = create(:trigger_binding, project: @project, workflow: @workflow, created_by: @owner, event_type: "webhook.received")
    admins_session = create(:terminal_session, :agent_session, project: @project, user: @admin, state: "running")
    owners_session = create(:terminal_session, :agent_session, project: @project, user: @owner, state: "running")

    @project.update!(visibility: "company_owners")

    assert_equal [ @owner ], team.reload.members.to_a
    assert_equal @owner, trigger.reload.created_by
    assert_equal @owner, own_trigger.reload.created_by
    audit = Audit.find_by!(auditable: trigger, action: WorkflowTriggers::RunAs::AUDIT_ACTION)
    assert_match(/runs as Dana Owner instead of Ada Admin/, audit.comment)
    assert_equal "cancelled", admins_session.reload.state
    assert_equal "running", owners_session.reload.state
  end

  test "opening the project up takes nothing from anyone" do
    @project.update!(visibility: "company_owners")
    company_owner = create(:user, :owner, company: @company)
    trigger = create(:trigger_binding, project: @project, workflow: @workflow, created_by: company_owner,
                                       event_type: "webhook.received")

    @project.update!(visibility: "company_admins")

    assert_equal company_owner, trigger.reload.created_by
    assert_not Audit.exists?(auditable: trigger)
  end
end
