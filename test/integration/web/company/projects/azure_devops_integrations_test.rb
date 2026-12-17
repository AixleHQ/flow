# frozen_string_literal: true

require "test_helper"

# The connect, edit and test flows through the real endpoints. The thread running
# through all of them: a project administrator cannot widen their own reach by
# submitting ids — the approved installation is what grants access, and it is
# established out of band.
# These drive the connect/verify/repair flow end to end through the real
# IntegrationService, CredentialProvider and Client — none of which FakeAzureDevops
# replaces — so the WebMock stubs here ARE this flow's contract (R4), not stray
# stubs in a feature test.
class Web::Company::Projects::AzureDevopsIntegrationsTest < ActionDispatch::IntegrationTest
  setup do
    # No webhook base URL, so activation does not try to provision Service Hooks:
    # that path has its own test in subscription_service_test.
    with_azure_devops_enabled
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
    @azure_project_id = SecureRandom.uuid
    @installation = create(:azure_devops_installation, :active, :approved,
                           company: @company, allowed_project_ids: [ @azure_project_id ])
    sign_in_as(@user)
  end

  # The page never enumerates the organizations a company is bound to. Listing
  # them told every project member which Azure organizations the company works
  # with, and bought nothing: the user names the organization they mean and the
  # server resolves it against this company's own bindings.
  test "the page says only whether Azure is available, and lists no organizations" do
    get company_project_integrations_path(@project)

    assert_inertia_page "Projects/Integrations/IntegrationsPage"
    assert_inertia_props do |props|
      azure = props["azureDevops"]
      assert azure["enabled"]
      refute azure.key?("installations")
    end
    assert_not_requested :post, "#{AZURE_TOKEN_HOST}/#{@installation.tenant_id}/oauth2/v2.0/token"
  end

  test "the connect entry is hidden entirely on a deployment nobody configured" do
    with_azure_devops_unconfigured

    get company_project_integrations_path(@project)

    assert_inertia_props { |props| assert_equal false, props["azureDevops"]["enabled"] } # rubocop:disable Minitest/RefuteFalse
  end

  test "connecting binds the approved installation to one verified Azure project" do
    stub_azure_token(tenant_id: @installation.tenant_id)
    stub_project_get

    assert_difference -> { Integration.where(provider: "azure_devops").count }, 1 do
      post company_project_integrations_path(@project), params: {
        provider: "azure_devops",
        azure_devops_installation_id: @installation.id,
        azure_project_id: @azure_project_id
      }
    end

    integration = Integration.where(provider: "azure_devops").last
    assert integration.active?
    assert_equal @project.id, integration.project_id
    assert_equal @installation.id, integration.azure_devops_installation_id
    assert_equal "Customer Platform", integration.azure_project_name
    # Nothing secret reaches the settings blob, which is serialized whole.
    refute_match(/secret|token|password/i, integration.settings.to_json)
  end

  test "an Azure project outside the approved scope is refused" do
    post company_project_integrations_path(@project), params: {
      provider: "azure_devops",
      azure_devops_installation_id: @installation.id,
      azure_project_id: SecureRandom.uuid
    }

    assert_redirected_to company_project_integrations_path(@project)
    assert_match(/approved scope/, flash[:alert])
    assert_equal 0, Integration.where(provider: "azure_devops").count
  end

  test "another company's installation is refused even with a valid id" do
    foreign = create(:azure_devops_installation, :active, :approved, allowed_project_ids: [ @azure_project_id ])

    post company_project_integrations_path(@project), params: {
      provider: "azure_devops",
      azure_devops_installation_id: foreign.id,
      azure_project_id: @azure_project_id
    }

    assert_match(/No approved Azure organization installation/, flash[:alert])
    assert_equal 0, Integration.where(provider: "azure_devops").count
  end

  # The fastest path to a working connection, and the one a pilot uses: no Entra
  # work at all, at the cost of acting as the token's owner.
  test "PAT mode connects against a verified project and stores the token encrypted" do
    with_azure_devops_enabled(pat_mode: true)
    stub_request(:get, %r{/_apis/projects/#{@azure_project_id}}).to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: { id: @azure_project_id, name: "Customer Platform" }.to_json
    )

    post company_project_integrations_path(@project), params: {
      provider: "azure_devops", auth_mode: "pat",
      organization_slug: "contoso", azure_project_id: @azure_project_id,
      personal_access_token: "azdo-pilot-token"
    }

    integration = Integration.where(provider: "azure_devops").last
    assert integration.active?
    assert_equal "pat", integration.azure_auth_mode
    assert_nil integration.azure_devops_installation_id
    assert_equal "azdo-pilot-token", integration.azure_personal_access_token
    # The credentials column is encrypted and `settings` is serialized whole to
    # the browser, so neither may carry the token in the clear.
    refute_includes integration.credentials.to_s, "azdo-pilot-token"
    refute_includes integration.settings.to_json, "azdo-pilot-token"
  end

  # Azure authenticates a PAT as Basic with an empty username; an Entra token is
  # Bearer. The two are not interchangeable, so assert the wire shape.
  test "PAT mode authenticates with basic auth rather than a bearer token" do
    with_azure_devops_enabled(pat_mode: true)
    expected = "Basic #{Base64.strict_encode64(':azdo-pilot-token')}"
    stub_request(:get, %r{/_apis/projects/#{@azure_project_id}})
      .with(headers: { "Authorization" => expected })
      .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                 body: { id: @azure_project_id, name: "Customer Platform" }.to_json)

    post company_project_integrations_path(@project), params: {
      provider: "azure_devops", auth_mode: "pat",
      organization_slug: "contoso", azure_project_id: @azure_project_id,
      personal_access_token: "azdo-pilot-token"
    }

    # The stub only matches the Basic header, so an active connection is itself
    # the assertion that nothing sent a bearer token.
    assert Integration.where(provider: "azure_devops").last.active?
    # No Entra exchange happens in this mode at all.
    assert_not_requested :post, %r{login\.microsoftonline\.com}
  end

  test "PAT mode is refused while the deployment has it switched off" do
    post company_project_integrations_path(@project), params: {
      provider: "azure_devops", auth_mode: "pat",
      organization_slug: "contoso", azure_project_id: @azure_project_id,
      personal_access_token: "azdo-secret"
    }

    assert_match(/PAT mode is not enabled/, flash[:alert])
  end

  test "a connection whose selected project is unreachable is recorded as an error, not as connected" do
    stub_azure_token(tenant_id: @installation.tenant_id)
    stub_request(:get, %r{/_apis/projects/#{@azure_project_id}}).to_return(status: 403, body: "")

    post company_project_integrations_path(@project), params: {
      provider: "azure_devops",
      azure_devops_installation_id: @installation.id,
      azure_project_id: @azure_project_id
    }

    integration = Integration.where(provider: "azure_devops").last
    assert integration.error?
    assert_match(/permission_denied/, integration.settings["error"])
  end

  test "update no longer runs Coder's settings logic against another provider" do
    integration = create_connected_integration

    patch company_project_integration_path(@project, integration), params: {
      enabled_capabilities: [ "repositories.read" ]
    }

    assert_redirected_to company_project_integrations_path(@project)
    assert_equal [ "repositories.read" ], integration.reload.azure_enabled_capabilities
  end

  test "an Azure connection is not routed through the Coder settings path" do
    integration = create_connected_integration

    # Coder's own service refuses a non-Coder row; reaching it at all would mean
    # the Azure branch never ran.
    patch company_project_integration_path(@project, integration), params: {
      enabled_capabilities: [ "repositories.read" ]
    }

    assert_equal "Integration settings saved", flash[:notice]
    refute_match(/Only Coder integrations/, flash[:alert].to_s)
  end

  # Regression: `present?` meant unticking every box submitted an empty list that
  # was read as "said nothing", so the one edit a user makes to revoke everything
  # was the one that silently did not work.
  test "unticking every capability revokes them all" do
    integration = create_connected_integration

    patch company_project_integration_path(@project, integration), params: { enabled_capabilities: [] }

    assert_empty integration.reload.azure_enabled_capabilities
  end

  test "an unknown capability is not persisted on create" do
    stub_azure_token(tenant_id: @installation.tenant_id)
    stub_project_get

    post company_project_integrations_path(@project), params: {
      provider: "azure_devops", azure_devops_installation_id: @installation.id,
      azure_project_id: @azure_project_id,
      enabled_capabilities: [ "repositories.read", "project_collection_administer" ]
    }

    integration = Integration.where(provider: "azure_devops").last
    assert_equal %w[repositories.read], integration.azure_enabled_capabilities
  end

  # Regression: mark_error used save!, and the commonest way to reach it is a
  # connection whose Azure project has left the approved scope — which is exactly
  # what the model rejects, so recording the failure raised a 500 instead.
  test "a connection outside the approved scope reports the failure instead of raising" do
    integration = create_connected_integration
    @installation.update!(allowed_project_ids: [ SecureRandom.uuid ])

    post test_connection_company_project_integration_path(@project, integration)

    assert_response :redirect
    assert_match(/Connection failed/, flash[:alert])
    assert integration.reload.error?
    assert_equal "not_authorized", integration.settings["error"]
  end

  # `settings` reaches the browser whole, which IntegrationResource's own comment
  # states as an invariant: provider text does not belong in it, and a repaired
  # connection must not keep shipping the old failure.
  test "only the stable error code is stored, and a successful re-verify clears it" do
    integration = create_connected_integration
    stub_azure_token(tenant_id: @installation.tenant_id)
    stub_request(:get, %r{/_apis/projects/}).to_return(
      status: 403, headers: { "Content-Type" => "application/json" },
      body: { message: "TF400813: The user 'x' is not authorized to access this resource." }.to_json
    )
    post test_connection_company_project_integration_path(@project, integration)

    settings = integration.reload.settings
    assert_equal "permission_denied", settings["error"]
    refute settings.key?("error_message")
    refute_match(/TF400813/, settings.to_json)

    stub_project_get
    post test_connection_company_project_integration_path(@project, integration)

    assert integration.reload.active?
    refute integration.settings.key?("error")
  end

  test "test_connection re-verifies without mutating anything in Azure" do
    integration = create_connected_integration
    stub_azure_token(tenant_id: @installation.tenant_id)
    stub_project_get

    post test_connection_company_project_integration_path(@project, integration)

    assert_equal "Connection verified. Azure cannot reach this deployment, so it has no Service Hooks", flash[:notice]
    assert integration.reload.active?
  end

  test "a verified connection whose Service Hooks Azure refuses says so in red" do
    integration = create_connected_integration
    with_azure_devops_enabled(webhook_base_url: "https://aixle.test")
    stub_request(:post, %r{/_apis/hooks/subscriptions}).to_return(status: 403, body: "")

    post test_connection_company_project_integration_path(@project, integration)

    assert_match(/\AConnection verified, but these Service Hooks are not delivering: build\.complete.*\(permission_denied\)\z/,
                 flash[:alert])
    assert integration.reload.active?
  end

  test "a throttled test is reported without a wait and leaves the connection working" do
    integration = create_connected_integration
    throttled = stub_request(:get, %r{/_apis/projects/#{@azure_project_id}})
                .to_return(status: 429, headers: { "Retry-After" => "20" }, body: "")
    WebMock.reset_executed_requests!

    post test_connection_company_project_integration_path(@project, integration)

    assert_equal "Connection failed: Azure is throttling this connection", flash[:alert]
    assert_requested throttled, times: 1
    assert integration.reload.active?
    assert_not integration.settings.key?("error")
  end

  test "inspecting an organization already connected reports a throttled Azure without a wait, not an empty project list" do
    create_connected_integration
    stub_request(:get, %r{/#{@installation.organization_slug}/_apis/git/repositories}).to_return(
      status: 302, headers: { "WWW-Authenticate" => "Bearer authorization_uri=#{AZURE_TOKEN_HOST}/#{@installation.tenant_id}" }
    )
    throttled = stub_request(:get, %r{/_apis/projects}).to_return(status: 429, headers: { "Retry-After" => "20" }, body: "")
    WebMock.reset_executed_requests!

    post azure_devops_inspect_company_project_integrations_path(@project),
         params: { organization: @installation.organization_slug }, as: :json

    assert_response :unprocessable_content
    assert_equal [ "rate_limited", "Azure is throttling this connection" ], response.parsed_body.values_at("error", "message")
    assert_requested throttled, times: 1
  end

  test "a test that a slow Azure has used up the request's time for stops there and leaves the connection working" do
    second_project_id = SecureRandom.uuid
    @installation.update!(allowed_project_ids: [ @azure_project_id, second_project_id ])
    integration = create_connected_integration(azure_project_ids: [ @azure_project_id, second_project_id ])
    stub_request(:get, %r{/_apis/projects/#{@azure_project_id}}).to_return(
      answer_after_the_whole_limit({ status: 200, headers: { "Content-Type" => "application/json" },
                                     body: { id: @azure_project_id, name: "Customer Platform" }.to_json },
                                   limit: Http::Deadline.connect_limit)
    )
    WebMock.reset_executed_requests!

    post test_connection_company_project_integration_path(@project, integration)

    assert_equal "Connection failed: Azure did not answer in time: this request ran out of time for calls to it", flash[:alert]
    assert_not_requested :get, %r{/_apis/projects/#{second_project_id}}
    assert integration.reload.active?
  end

  test "inspecting an organization stops once a slow Azure has used up the request's time" do
    create_connected_integration
    stub_request(:get, %r{/#{@installation.organization_slug}/_apis/git/repositories}).to_return(
      answer_after_the_whole_limit(
        { status: 302, headers: { "WWW-Authenticate" => "Bearer authorization_uri=#{AZURE_TOKEN_HOST}/#{@installation.tenant_id}" } },
        limit: Http::Deadline.connect_limit
      )
    )
    WebMock.reset_executed_requests!

    post azure_devops_inspect_company_project_integrations_path(@project),
         params: { organization: @installation.organization_slug }, as: :json

    assert_response :unprocessable_content
    assert_equal "timeout", response.parsed_body["error"]
    assert_not_requested :get, %r{/_apis/projects}
  end

  test "a test answered with a sign-in page marks the connection, which a wait would not fix" do
    integration = create_connected_integration
    stub_request(:get, %r{/_apis/projects/#{@azure_project_id}})
      .to_return(status: 203, headers: { "Content-Type" => "text/html" }, body: "<html>Sign in</html>")

    post test_connection_company_project_integration_path(@project, integration)

    assert_match(/Connection failed/, flash[:alert])
    assert integration.reload.error?
  end

  test "a failed test marks the connection without destroying it or its repositories" do
    integration = create_connected_integration
    repository = create(:repository, :azure_devops, integration: integration, scope: @project)
    stub_azure_token(tenant_id: @installation.tenant_id)
    stub_request(:get, %r{/_apis/projects/}).to_return(status: 404, body: "")

    post test_connection_company_project_integration_path(@project, integration)

    assert_match(/Connection failed/, flash[:alert])
    assert integration.reload.error?
    assert Repository.exists?(repository.id)
  end

  # In place: the connection keeps its id and repositories, and the edit
  # dialog's list arrives as the projects to cover.
  test "a connection's Azure projects are edited in place" do
    integration = create_connected_integration
    repository = create(:repository, :azure_devops, integration: integration, scope: @project)
    added = SecureRandom.uuid
    @installation.update!(allowed_project_ids: [ @azure_project_id, added ])
    stub_request(:get, %r{/_apis/projects/#{added}}).to_return(
      status: 200, headers: { "Content-Type" => "application/json" }, body: { id: added, name: "Payments" }.to_json
    )

    patch company_project_integration_path(@project, integration),
          params: { azure_project_ids: [ @azure_project_id, added ], enabled_capabilities: [ "repositories.read" ] }

    assert_redirected_to company_project_integrations_path(@project)
    assert_equal "Integration settings saved", flash[:notice]
    integration.reload
    assert_equal [ @azure_project_id, added ], integration.azure_project_ids
    assert_equal [ "repositories.read" ], integration.azure_enabled_capabilities
    assert Repository.exists?(repository.id)
  end

  # The dialog stays open and says why, so nothing it holds is lost.
  test "a refused project edit answers with a validation error and changes nothing" do
    integration = create_connected_integration

    patch company_project_integration_path(@project, integration),
          params: { azure_project_ids: [ @azure_project_id, SecureRandom.uuid ], enabled_capabilities: [] }

    assert_redirected_to company_project_integrations_path(@project)
    assert_match(/not approved for/, Array(session["inertia_errors"][:azure_project_ids]).to_sentence)
    integration.reload
    assert_equal [ @azure_project_id ], integration.azure_project_ids
    assert_equal AzureDevops::IntegrationService::DEFAULT_CAPABILITIES, integration.azure_enabled_capabilities
  end

  test "the edit dialog lists the approved projects the application can reach" do
    integration = create_connected_integration
    stub_projects_list

    get azure_devops_projects_company_project_integration_path(@project, integration), as: :json

    assert_response :success
    assert_equal [ { "id" => @azure_project_id, "name" => "Customer Platform" } ], response.parsed_body["projects"]
  end

  # What Azure granted, as far as Flow recorded it: who approved the
  # organization, and the state of each Service Hook of a connected project.
  test "the page carries what each Azure connection was granted" do
    integration = create_connected_integration
    create(:azure_devops_subscription, integration: integration, azure_project_id: @azure_project_id,
                                       status: :error, error_code: "permission_denied")

    get company_project_integrations_path(@project)

    assert_inertia_props do |props|
      connection = props["azureDevops"]["connections"][integration.id.to_s]
      assert_equal [ "shared_app", nil ], connection.values_at("credentialKind", "clientId")
      assert_equal @installation.approved_by.name, connection["approvedBy"]
      assert_equal [ { "projectId" => @azure_project_id, "eventType" => "build.complete", "status" => "error",
                       "errorCode" => "permission_denied" } ], connection["serviceHooks"]
    end
  end

  # Flow granted the customer's own app nothing, so the page names the app and
  # leaves its access to what Test connection checks.
  test "a connection on the customer's own Entra app carries that app, for the edit dialog's setup script" do
    integration = create_connected_integration
    @installation.update_columns(credential_kind: "federated", app_config_key: nil)

    get company_project_integrations_path(@project)

    assert_inertia_props do |props|
      connection = props["azureDevops"]["connections"][integration.id.to_s]
      assert_equal [ "federated", @installation.client_id ], connection.values_at("credentialKind", "clientId")
    end
  end

  private

  def create_connected_integration(azure_project_ids: [ @azure_project_id ])
    stub_azure_token(tenant_id: @installation.tenant_id)
    azure_project_ids.each { |id| stub_project_get(id) }
    AzureDevops::IntegrationService.new(company: @company, connected_by: @user, project: @project)
                                   .create_with_installation(installation_id: @installation.id,
                                                             azure_project_ids: azure_project_ids)
  end

  # An answer that took the request's whole limit for provider calls (Http::Deadline),
  # without the test waiting for it.
  def answer_after_the_whole_limit(response, limit: Http::Deadline.web_limit)
    lambda do |_request|
      Current.provider_deadline -= limit
      response
    end
  end

  def stub_projects_list
    stub_request(:get, %r{/_apis/projects}).to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: {
        value: [
          { id: @azure_project_id, name: "Customer Platform", visibility: "private", state: "wellFormed" },
          { id: SecureRandom.uuid, name: "Unapproved", visibility: "private", state: "wellFormed" }
        ]
      }.to_json
    )
  end

  def stub_project_get(id = @azure_project_id)
    stub_request(:get, %r{/_apis/projects/#{id}}).to_return(
      status: 200, headers: { "Content-Type" => "application/json" },
      body: { id: id, name: "Customer Platform" }.to_json
    )
  end
end
