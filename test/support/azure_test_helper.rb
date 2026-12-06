# frozen_string_literal: true

# Builds the world an Azure credential needs: a connected Cloud access integration, an Azure
# role, and a running workflow step session that has the role attached.
module AzureTestHelper
  def azure_step_session(role_name: "ops", attach: true, **role_attributes)
    company = create(:company)
    user = create(:user, :admin, company: company)
    project = create(:project, company: company, owner: user)
    integration = create(:integration, :cloud_access, company: company, project: project)
    role = create(:azure_role, integration: integration, name: role_name, **role_attributes)
    workflow = create(:workflow, scope: project)
    step = create(:step, workflow: workflow, azure_role_ids: attach ? [ role.id ] : [])
    workflow_run = create(:workflow_run, workflow: workflow, project: project, user: user)
    session = create(:terminal_session, :running, user: user, project: project, session_type: "workflow_step")
    create(:step_run, :running, workflow_run: workflow_run, step: step, terminal_session: session)
    { company: company, user: user, project: project, integration: integration, role: role,
      workflow: workflow, step: step, session: session.reload }
  end

  def stub_entra_client!(fake = FakeEntraClient.new)
    AzureAccess::EntraClient.stubs(:new).returns(fake)
    fake
  end
end
