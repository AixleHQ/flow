# frozen_string_literal: true

# Shared setup for the Azure DevOps adapter tests.
#
# The feature is offered exactly when an operator has configured something that
# can reach Azure, so "enabled" in these tests means "a usable app
# configuration exists" rather than a flag being set. `with_azure_devops_enabled`
# supplies a complete one; the app credential is a client secret rather than a
# certificate because the certificate path has its own focused test.
# `with_azure_devops_unconfigured` is the other side — a deployment where nobody
# has set the feature up.
module AzureDevopsTestHelper
  AZURE_TOKEN_HOST = "https://login.microsoftonline.com"
  AZURE_API_HOST = "https://dev.azure.com"
  FEDERATION_ISSUER = "https://flow.example.com/oidc/azure-devops"

  # `webhook_base_url` is what switches Service Hooks on: absent, the feature
  # is off and nothing is provisioned, which is the default here because most
  # tests are about the on-demand path.
  def with_azure_devops_enabled(pat_mode: false, credential_generation: "v1", webhook_base_url: nil, federation: false)
    serve_federation_issuer if federation
    Settings.stubs(:azure_devops).returns(
      Hashie::Mash.new(
        pat_mode_enabled: pat_mode,
        # A deployment that is an issuer is reachable, so its own domain would turn
        # Service Hooks on as well; they stay off unless a test asks for them.
        webhook_base_url: webhook_base_url || ("http://localhost:4000" if federation),
        resource: "https://app.vssps.visualstudio.com/.default",
        login_host: AZURE_TOKEN_HOST,
        api_host: AZURE_API_HOST,
        git_credentials_url: "http://web:4002/azure/git/credentials",
        token_refresh_skew: 300,
        # Zero, so the completion-confirmation loop does not spend real seconds
        # in the suite. The interval is configuration precisely so no test has to
        # stub sleep (docs/testing.md R7).
        completion_poll_interval: 0,
        open_timeout: 1,
        read_timeout: 2,
        apps: {
          "default" => {
            "client_id" => "11111111-1111-1111-1111-111111111111",
            "client_secret" => "operator-secret",
            "credential_generation" => credential_generation
          }
        }
      )
    )
  end

  # A deployment Entra can reach over HTTPS, which is what makes it the issuer
  # customer-owned Entra apps trust (AzureDevops::FederationConfig). The test
  # environment itself is plain http on a local host, and so is not one.
  def serve_federation_issuer
    Settings.stubs(:protocol).returns("https")
    Settings.stubs(:domain).returns("flow.example.com")
  end

  # Federation and no shared app at all.
  def with_azure_devops_federation_only
    serve_federation_issuer
    Settings.stubs(:azure_devops).returns(
      Hashie::Mash.new(
        pat_mode_enabled: false, resource: "https://app.vssps.visualstudio.com/.default",
        login_host: AZURE_TOKEN_HOST, api_host: AZURE_API_HOST, token_refresh_skew: 300,
        open_timeout: 1, read_timeout: 2, completion_poll_interval: 0, webhook_base_url: "http://localhost:4000",
        apps: { "default" => { "client_id" => nil } }
      )
    )
  end

  # No client id and no credential: nothing an operator did makes Azure
  # reachable, so the feature is not offered at all.
  def with_azure_devops_unconfigured
    Settings.stubs(:azure_devops).returns(
      Hashie::Mash.new(pat_mode_enabled: false, apps: { "default" => { "client_id" => nil } })
    )
  end

  # The Entra client-credentials exchange. Returns the stub so a test can assert
  # how many times it was hit — "the cache served the second call" is a claim
  # about request count, not about state.
  def stub_azure_token(tenant_id:, token: "azure-access-token", expires_in: 3600, status: 200, body: nil)
    stub_request(:post, "#{AZURE_TOKEN_HOST}/#{tenant_id}/oauth2/v2.0/token")
      .to_return(
        status: status,
        headers: { "Content-Type" => "application/json" },
        body: (body || { access_token: token, token_type: "Bearer", expires_in: expires_in }).to_json
      )
  end

  # Inject the canonical fakes for the app-owned Azure adapters (R3). Use this in
  # caller tests — tool handlers, controllers, jobs — instead of scattering
  # `stub_request` through them: WebMock stubs belong in the adapter contract
  # tests, which are what keep these fakes honest (R4, docs/testing.md §4).
  #
  # CredentialProvider and Client stay REAL, because the authorization chain is
  # usually the thing under test; only the HTTP-shaped services above it are
  # replaced. An Entra token stub is still needed, so this installs one.
  AzureFakes = Struct.new(:repositories, :pull_requests, :work_items, :builds, keyword_init: true)

  def stub_azure_devops!(integration: nil, **overrides)
    if integration&.azure_devops_installation
      stub_azure_token(tenant_id: integration.azure_devops_installation.tenant_id)
    end

    fakes = AzureFakes.new(
      repositories: FakeAzureDevops::RepositoryService.new(integration, **overrides.fetch(:repositories, {})),
      pull_requests: FakeAzureDevops::PullRequestService.new(integration, **overrides.fetch(:pull_requests, {})),
      work_items: FakeAzureDevops::WorkItemService.new(integration, **overrides.fetch(:work_items, {})),
      builds: FakeAzureDevops::BuildService.new(integration, **overrides.fetch(:builds, {}))
    )

    AzureDevops::RepositoryService.stubs(:new).returns(fakes.repositories)
    AzureDevops::PullRequestService.stubs(:new).returns(fakes.pull_requests)
    AzureDevops::WorkItemService.stubs(:new).returns(fakes.work_items)
    AzureDevops::BuildService.stubs(:new).returns(fakes.builds)
    fakes
  end

  def azure_url(organization, *segments, **query)
    path = segments.map { |s| ERB::Util.url_encode(s.to_s) }.join("/")
    url = "#{AZURE_API_HOST}/#{ERB::Util.url_encode(organization)}/#{path}"
    query.present? ? "#{url}?#{query.to_query}" : url
  end
end
