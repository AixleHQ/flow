# frozen_string_literal: true

require "test_helper"

module AzureDevops
  # list_available against Azure's HTTP boundary (WebMock): the real credential chain
  # and client run, so a throttled or silent Azure is met the way production meets it.
  class RepositoryServiceTest < ActiveSupport::TestCase
    setup do
      with_azure_devops_enabled
      @integration = create(:integration, :azure_devops, :active)
      @first = @integration.azure_project_ids.first
      @second = SecureRandom.uuid
      @integration.azure_devops_installation.update!(allowed_project_ids: [ @first, @second ])
      @integration.update!(settings: @integration.settings.merge("azure_project_ids" => [ @first, @second ]))
      stub_azure_token(tenant_id: @integration.azure_devops_installation.tenant_id)
      @organization = @integration.azure_organization_slug
      @service = RepositoryService.new(@integration)
    end

    def repositories_url(project_id) = %r{#{Regexp.escape(AZURE_API_HOST)}/#{@organization}/#{project_id}/_apis/git/repositories}

    test "a throttled Azure says why it lists no branches instead of offering none" do
      Current.retry_wait_left = 1.0
      stub_request(:get, %r{#{repositories_url(@first)}/repo-guid}).to_return(status: 429, headers: { "Retry-After" => "30" }, body: "")

      error = assert_raises(::RepositoryService::ListingFailed) { @service.list_branches("repo-guid") }

      assert_equal "Azure DevOps is rate limiting this connection, so no branches could be listed. Try again in a minute.",
                   error.message
    end

    def stub_repositories(project_id, name)
      repo = { id: SecureRandom.uuid, name: name, defaultBranch: "refs/heads/main", project: { id: project_id, name: "Proj #{name}" } }
      stub_request(:get, repositories_url(project_id))
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { value: [ repo ] }.to_json)
    end

    test "lists the repositories of every project of the connection" do
      stub_repositories(@first, "api")
      stub_repositories(@second, "web")

      assert_equal %w[api web], @service.list_available.pluck(:name)
    end

    test "a project Azure refuses is skipped and the others are still listed" do
      stub_request(:get, repositories_url(@first)).to_return(status: 403, body: "")
      stub_repositories(@second, "web")

      assert_equal %w[web], @service.list_available.pluck(:name)
    end

    test "a throttled Azure ends the listing at the first project and says so" do
      Current.retry_wait_left = 1.0
      throttled = stub_request(:get, repositories_url(@first)).to_return(status: 429, headers: { "Retry-After" => "30" }, body: "")
      untouched = stub_request(:get, repositories_url(@second))

      error = assert_raises(::RepositoryService::ListingFailed) { @service.list_available }

      assert_equal "Azure DevOps is rate limiting this connection, so no repositories could be listed. Try again in a minute.",
                   error.message
      assert_empty error.partial
      assert_requested throttled, times: 1
      assert_not_requested untouched
    end

    test "an Azure that stops answering keeps what was read and says the list is incomplete" do
      stub_repositories(@first, "api")
      stub_request(:get, repositories_url(@second)).to_timeout

      error = assert_raises(::RepositoryService::ListingFailed) { @service.list_available }

      assert_equal "Azure DevOps did not answer, so the list is incomplete. Try again in a minute.", error.message
      assert_equal %w[api], error.partial.pluck(:name)
    end
  end
end
