# frozen_string_literal: true

require "test_helper"

module AzureDevops
  # Contract tests: PullRequestService against Azure's pull request payloads, for
  # what the pull-request port reads from it. FakeAzureDevops::PullRequestService
  # returns the shapes pinned here.
  class PullRequestServiceTest < ActiveSupport::TestCase
    COMMIT = "0f3a9c2e5b7d1f4a6c8e0b2d4f6a8c0e2b4d6f8a"

    setup do
      with_azure_devops_enabled
      resolve_hosts_publicly!
      @integration = create(:integration, :azure_devops, :active,
                            enabled_capabilities: IntegrationService::ALL_CAPABILITIES)
      stub_azure_token(tenant_id: @integration.azure_devops_installation.tenant_id)
      @org = CredentialProvider.client_for(@integration).last.organization
      @repository = create(:repository, :azure_devops, integration: @integration, scope: @integration.project,
                                        azure_repository_name: "api")
      @service = PullRequestService.new(@integration)
    end

    def json(body) = { status: 200, headers: { "Content-Type" => "application/json" }, body: body.to_json }

    def pull_requests_url = %r{/_apis/git/repositories/#{@repository.external_id}/pullrequests}

    def azure_pull_request(id: 9, status: "active", **attrs)
      {
        pullRequestId: id, status: status, title: "Fix", isDraft: false, description: "Why",
        sourceRefName: "refs/heads/feature/1", targetRefName: "refs/heads/main", mergeStatus: "succeeded",
        createdBy: { displayName: "Ada" }, creationDate: "2026-11-30T10:00:00Z",
        lastMergeSourceCommit: { commitId: COMMIT },
        repository: { id: @repository.external_id, project: { id: @repository.external_project_id },
                      webUrl: @repository.clone_url }
      }.merge(attrs)
    end

    test "a list filters by source branch and carries each pull request's head commit and link" do
      stub_request(:get, pull_requests_url)
        .with(query: hash_including("searchCriteria.sourceRefName" => "refs/heads/feature/1",
                                    "searchCriteria.status" => "active"))
        .to_return(json(value: [ azure_pull_request ]))

      listed = @service.list(@repository, state: "active", source_branch: "feature/1")

      assert_equal [ [ 9, COMMIT, "#{@repository.clone_url}/pullrequest/9" ] ],
                   listed[:pull_requests].map { |pr| pr.values_at(:id, :last_merge_source_commit, :url) }
    end

    test "an update retargets with a qualified ref and abandons through status" do
      patch = stub_request(:patch, %r{#{pull_requests_url}/9\?})
              .with(body: { targetRefName: "refs/heads/release", status: "abandoned" }.to_json)
              .to_return(json(azure_pull_request(status: "abandoned", targetRefName: "refs/heads/release")))

      updated = @service.update(@repository, 9, target_branch: "release", status: "abandoned")

      assert_requested patch
      assert_equal [ "abandoned", "release" ], updated.values_at(:status, :target_branch)
      assert_raises(ValidationFailed) { @service.update(@repository, 9, status: "completed") }
      assert_requested patch, times: 1
    end

    test "changed files name a rename's original path" do
      stub_request(:get, %r{#{pull_requests_url}/9/iterations\?}).to_return(json(value: [ { id: 1 }, { id: 2 } ]))
      stub_request(:get, %r{#{pull_requests_url}/9/iterations/2/changes\?}).to_return(json(changeEntries: [
        { changeType: "edit, rename", originalPath: "/app/old.rb", item: { path: "/app/moved.rb" } }
      ]))

      changes = @service.changes(@repository, 9)

      assert_equal [ { path: "/app/moved.rb", original_path: "/app/old.rb", change_type: "edit, rename" } ],
                   changes[:changes]
    end

    test "completing without a strategy leaves the choice to Azure and still sends the reviewed commit" do
      stub_request(:get, %r{#{pull_requests_url}/9\?})
        .to_return(json(azure_pull_request)).then
        .to_return(json(azure_pull_request(status: "completed")))
      stub_request(:patch, %r{#{pull_requests_url}/9\?}).to_return(json(azure_pull_request))

      result = @service.complete(@repository, 9, expected_commit: COMMIT)

      assert result[:completed]
      assert_requested(:patch, %r{#{pull_requests_url}/9\?}) do |request|
        body = JSON.parse(request.body)
        body.dig("lastMergeSourceCommit", "commitId") == COMMIT && !body["completionOptions"].key?("mergeStrategy")
      end
    end

    test "the connection's own identity comes from Connection Data" do
      stub_request(:get, "https://dev.azure.com/#{@org}/_apis/connectionData?api-version=7.1-preview.1")
        .to_return(json(authenticatedUser: { id: "6a2c0000-0000-4000-8000-000000000001", providerDisplayName: "Aixle" }))

      assert_equal({ id: "6a2c0000-0000-4000-8000-000000000001", name: "Aixle" }, @service.own_identity)
    end

    test "Connection Data without an identity is reported, not voted with" do
      stub_request(:get, %r{/_apis/connectionData\?}).to_return(json(authenticatedUser: {}))

      assert_raises(IntegrationUnavailable) { @service.own_identity }
    end
  end
end
