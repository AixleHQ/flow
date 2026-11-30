# frozen_string_literal: true

require "test_helper"

# The Azure-only tools the pull-request port does not model: reviewers, branch
# policies and builds. Votes and completion go through pull_request_review and
# pull_request_merge (test/services/pull_requests/azure_devops/provider_test.rb).
class InternalTools::AzureDevopsParityToolsTest < ActiveSupport::TestCase
  setup do
    with_azure_devops_enabled
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @integration = create(:integration, :azure_devops, :active, company: @company, connected_by: @user,
                                        enabled_capabilities: AzureDevops::IntegrationService::ALL_CAPABILITIES)
    @project = @integration.project
    @repository = create(:repository, :azure_devops, integration: @integration, scope: @project)
    @session = create(:terminal_session, :running, user: @user, project: @project)
    @session.repositories << @repository
    @session.integrations << @integration
    @fakes = stub_azure_devops!(integration: @integration)
  end

  def run_tool(klass, params)
    klass.new(params: params, session: @session).execute
  end

  test "a reviewer can be added" do
    result = run_tool(InternalTools::AzureDevopsAddPullRequestReviewer, {
      repository_id: @repository.id, pull_request_id: 9, reviewer_id: "identity-1"
    })

    assert_equal 0, result[:exit_code]
    call = @fakes.pull_requests.calls_to(:add_reviewer).last
    assert_equal "identity-1", call[:reviewer_id]
    # Optional unless asked: a required reviewer blocks completion, which is not
    # something to acquire from a default.
    refute call[:required]
  end

  test "a required reviewer is only required when asked for" do
    run_tool(InternalTools::AzureDevopsAddPullRequestReviewer, {
      repository_id: @repository.id, pull_request_id: 9, reviewer_id: "identity-1", required: true
    })

    assert @fakes.pull_requests.calls_to(:add_reviewer).last[:required]
  end

  test "policy evaluations report what is still blocking rather than a build result" do
    @fakes = stub_azure_devops!(integration: @integration, builds: {
      policies: {
        pull_request_id: 9, blocking_count: 2, all_blocking_satisfied: false,
        unsatisfied: [ "Minimum number of reviewers" ],
        evaluations: [ { id: "e1", status: "approved", type: "Build", blocking: true },
                       { id: "e2", status: "queued", type: "Minimum number of reviewers", blocking: true } ]
      }
    })

    result = run_tool(InternalTools::AzureDevopsGetPullRequestPolicies,
                      { repository_id: @repository.id, pull_request_id: 9 })

    body = JSON.parse(result[:stdout])
    assert_equal false, body["all_blocking_satisfied"] # rubocop:disable Minitest/RefuteFalse
    assert_equal [ "Minimum number of reviewers" ], body["unsatisfied"]
    assert_equal 2, body["blocking_count"]
  end

  # == reviewers and votes ==

  test "reviewers are listed with a readable label for Azure's numeric vote" do
    result = run_tool(InternalTools::AzureDevopsListPullRequestReviewers,
                      { repository_id: @repository.id, pull_request_id: 9 })

    reviewer = JSON.parse(result[:stdout])["reviewers"].first
    assert_equal "reset", reviewer["vote_label"]
    assert reviewer["required"]
  end

  # == builds ==

  # That the query carries repositoryType=TfsGit — without which Azure silently
  # ignores the repository filter — is pinned by the adapter's contract test.
  test "listing builds scopes to the repository and branch the caller named" do
    result = run_tool(InternalTools::AzureDevopsListBuilds,
                      { integration_id: @integration.id, repository_id: @repository.id, branch: "main" })

    assert_equal 0, result[:exit_code]
    assert_equal "main", JSON.parse(result[:stdout])["builds"].first["branch"]
    call = @fakes.builds.last_call
    assert_equal @repository.id, call[:repository].id
    assert_equal "main", call[:branch]
  end

  test "a repository belonging to another connection is refused" do
    other = create(:integration, :azure_devops, :active, company: @company, connected_by: @user)
    foreign = create(:repository, :azure_devops, integration: other, scope: other.project)
    @session.repositories << foreign

    result = run_tool(InternalTools::AzureDevopsListBuilds,
                      { integration_id: @integration.id, repository_id: foreign.id })

    assert_equal 1, result[:exit_code]
    assert_empty @fakes.builds.calls_to(:list)
  end

  test "builds cannot be read without the builds.read capability" do
    @integration.settings = @integration.settings.merge("enabled_capabilities" => [ "repositories.read" ])
    @integration.save!

    result = run_tool(InternalTools::AzureDevopsListBuilds, { integration_id: @integration.id })

    assert_equal 1, result[:exit_code]
    assert_match(/builds.read/, result[:stderr])
  end
end
