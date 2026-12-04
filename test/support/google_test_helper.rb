# frozen_string_literal: true

# Builds the world a Google token exchange needs: a connected integration, a service account
# role, and a running workflow step session that has the role attached.
module GoogleTestHelper
  def google_step_session(role_name: "reports", attach: true)
    company = create(:company)
    user = create(:user, :admin, company: company)
    project = create(:project, company: company, owner: user)
    integration = create(:integration, :cloud_access, company: company, project: project)
    role = create(:google_role, integration: integration, name: role_name)
    workflow = create(:workflow, scope: project)
    step = create(:step, workflow: workflow, google_role_ids: attach ? [ role.id ] : [])
    workflow_run = create(:workflow_run, workflow: workflow, project: project, user: user)
    session = create(:terminal_session, :running, user: user, project: project, session_type: "workflow_step")
    create(:step_run, :running, workflow_run: workflow_run, step: step, terminal_session: session)
    { company: company, user: user, project: project, integration: integration, role: role,
      workflow: workflow, step: step, session: session.reload }
  end

  def stub_google_sts_client!(fake = FakeGoogleStsClient.new)
    GoogleAccess::StsClient.stubs(:new).returns(fake)
    fake
  end
end
