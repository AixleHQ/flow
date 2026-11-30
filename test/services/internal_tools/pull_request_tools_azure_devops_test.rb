# frozen_string_literal: true

require "test_helper"

# The pull_request_* tools on an Azure DevOps repository, through the real Azure
# adapter of the port over FakeAzureDevops (docs/testing.md §4).
class InternalTools::PullRequestToolsAzureDevopsTest < ActiveSupport::TestCase
  setup do
    with_azure_devops_enabled
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @integration = create(:integration, :azure_devops, :active, company: @company, connected_by: @user,
                                        enabled_capabilities: AzureDevops::IntegrationService::ALL_CAPABILITIES)
    @project = @integration.project
    @repository = create(:repository, :azure_devops, integration: @integration, scope: @project,
                                      azure_repository_name: "api")
    @session = create(:terminal_session, :running, user: @user, project: @project)
    @session.repositories << @repository
    @session.integrations << @integration
    @fakes = stub_azure_devops!(integration: @integration)
  end

  def run_tool(klass, params)
    klass.new(params: params, session: @session).execute
  end

  test "a session holding an Azure DevOps connection is served the pull request tools" do
    assert Tools::Context.for_session(@session).connected?(PullRequests::CAPABILITY)
  end

  test "the session's Azure repository is the one a pull request is read from" do
    result = run_tool(InternalTools::PullRequestGet, { pull_request: "#{@repository.clone_url}/pullrequest/9" })

    assert_equal 0, result[:exit_code]
    body = JSON.parse(result[:stdout])
    assert_equal [ @repository.id, 9, "open" ], [ body["repository_id"], body.dig("pull_request", "number"),
                                                  body.dig("pull_request", "state") ]
  end

  test "a pull request is opened on Azure through the operation ledger" do
    result = run_tool(InternalTools::PullRequestCreate, { repository_id: @repository.id, source_branch: "fix/2",
                                                          target_branch: "main", title: "Fix" })

    assert_equal 0, result[:exit_code]
    assert_equal [ "fix/2", "main", true ], @fakes.pull_requests.calls_to(:create).last.values_at(:source_branch,
                                                                                                    :target_branch, :draft)
    operation = PullRequestOperation.find_by!(repository: @repository, operation: "create")
    assert_equal "succeeded", operation.state
  end

  test "making a pull request as a person is refused on Azure DevOps, which has no personal identity here" do
    result = run_tool(InternalTools::PullRequestCreate, { repository_id: @repository.id, source_branch: "fix/2",
                                                          target_branch: "main", title: "Fix", user_id: @user.id })

    assert_equal "unsupported", JSON.parse(result[:stderr])["error"]
    assert_empty @fakes.pull_requests.calls_to(:create)
  end
end
