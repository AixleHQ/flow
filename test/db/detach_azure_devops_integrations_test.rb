# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261130120100_detach_azure_devops_integrations")

class DetachAzureDevopsIntegrationsTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @workflow = create(:workflow, scope: @project)
    @step = create(:step, workflow: @workflow)
    @coder = create(:integration, :coder, :active, company: @company, project: @project, connected_by: @user)
    @azure = create(:integration, :azure_devops, :active, company: @company, project: @project, connected_by: @user)
  end

  def migrate
    migration = DetachAzureDevopsIntegrations.new
    migration.suppress_messages { migration.up }
  end

  test "Azure DevOps connections leave workflows and steps; other integrations stay" do
    WorkflowResourceLink.insert_all([ { workflow_id: @workflow.id, integration_id: @coder.id, position: 1 },
                                      { workflow_id: @workflow.id, integration_id: @azure.id, position: 2 } ])
    StepResourceLink.insert_all([ { step_id: @step.id, integration_id: @azure.id, position: 1 } ])

    migrate
    migrate

    assert_equal [ @coder.id ], @workflow.reload.base_integration_ids
    assert_empty @step.reload.integration_ids
  end
end
