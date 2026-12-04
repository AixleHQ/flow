# frozen_string_literal: true

require "test_helper"

module AzureDevops
  # Self-service onboarding: a company binds itself to an Azure organization by
  # proving it controls it, instead of an operator vouching from a console.
  #
  # The proof is the whole point, so most of this file is about what happens
  # when it is absent, wrong, or belongs to someone who is not an administrator.
  class OnboardingTest < ActiveSupport::TestCase
    ENTITLEMENTS = "https://vsaex.dev.azure.com"

    setup do
      with_azure_devops_enabled
      @company = create(:company)
      @actor = create(:user, :admin, company: @company)
      @tenant = "79e1cf7c-9e26-468d-81f6-ce6f3b9783dd"
      @project_id = SecureRandom.uuid
      @onboarding = Onboarding.new(company: @company, actor: @actor)
    end

    # Discovery hits an ORGANIZATION-level git endpoint, which nothing else in
    # the adapter touches — so this stub cannot be shadowed by the project
    # listings below.
    def stub_tenant(organization: "contoso", tenant: @tenant)
      stub_request(:get, %r{#{AZURE_API_HOST}/#{organization}/_apis/git/repositories})
        .to_return(status: 302,
                   headers: { "WWW-Authenticate" => "Bearer authorization_uri=#{AZURE_TOKEN_HOST}/#{tenant}" })
    end

    def stub_admin_probe(status: 200, body: { members: [ { user: { principalName: "ada@contoso.com" } } ] })
      stub_request(:get, %r{#{ENTITLEMENTS}/contoso/_apis/userentitlements})
        .to_return(status: status, headers: { "Content-Type" => "application/json" }, body: body.to_json)
    end

    def stub_admin_project_list
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects\?.*\$top})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" } ] }.to_json)
    end

    # Creating a Service Hook needs a permission Azure gives only to project
    # administrators, so onboarding spends the token once on granting it to the
    # application rather than on creating subscriptions that would belong to a
    # person. Stubbed here because every `complete!` now passes through it.
    def stub_service_hook_grant(descriptor: nil)
      stub_request(:get, %r{https://vssps.dev.azure.com/contoso/_apis/identities})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { descriptor: descriptor || sp_descriptor } ] }.to_json)
      stub_request(:post, %r{#{AZURE_API_HOST}/contoso/_apis/accesscontrolentries/#{ServiceHookGrant::NAMESPACE_ID}})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { count: 1 }.to_json)
    end

    def sp_descriptor(oid = "9550df62-80e0-4551-821e-ba38e4a7e876")
      "Microsoft.VisualStudio.Services.Claims.AadServicePrincipal;#{@tenant}\\#{oid}"
    end

    # == the proof ==

    test "a first bind without a token is refused before anything is written" do
      stub_tenant

      error = assert_raises(ValidationFailed) { @onboarding.inspect!(organization: "contoso") }
      assert_match(/personal access token/, error.message)
      assert_equal 0, AzureDevopsInstallation.count
    end

    # Azure answers an invalid credential with a 302 to an HTML sign-in page
    # rather than a 401, so "did we get JSON" is the rule rather than the status.
    test "a token Azure bounces to a sign-in page is reported as invalid, not as a provider error" do
      stub_tenant
      stub_request(:get, %r{#{ENTITLEMENTS}/contoso/_apis/userentitlements})
        .to_return(status: 302, headers: { "Content-Type" => "text/html" }, body: "<html>sign in</html>")

      error = assert_raises(NotAuthorized) do
        @onboarding.inspect!(organization: "contoso", admin: AdminCredential.pat("bogus"))
      end
      assert_match(/not valid for organization/, error.message)
    end

    # A real token from someone who is not an administrator. The message has to
    # distinguish this from a bad token, because the fix is different.
    test "a non-administrator token is refused with the reason" do
      stub_tenant
      stub_admin_probe(status: 403, body: {})

      error = assert_raises(NotAuthorized) do
        @onboarding.inspect!(organization: "contoso", admin: AdminCredential.pat("valid-but-not-admin"))
      end
      assert_match(/cannot administer/, error.message)
      assert_match(/Member Entitlement Management/, error.message)
    end

    test "an organization with no Entra directory says so rather than failing obscurely" do
      stub_request(:get, %r{#{AZURE_API_HOST}/msaorg/_apis/git/repositories}).to_return(status: 302, headers: {})

      error = assert_raises(TenantDiscovery::NoTenant) do
        @onboarding.inspect!(organization: "msaorg", admin: AdminCredential.pat("x"))
      end
      assert_equal "organization_has_no_tenant", error.code
      assert_match(/personal access token instead/, error.message)
    end

    # == the happy path ==

    test "inspect proves control and lists what the administrator can see" do
      stub_tenant
      stub_admin_probe
      stub_admin_project_list

      result = @onboarding.inspect!(organization: "contoso", admin: AdminCredential.pat("admin-pat"))

      assert_equal "contoso", result.organization
      assert_equal @tenant, result.tenant_id
      assert_equal "ada@contoso.com", result.identity
      refute result.already_bound
      assert_equal [ @project_id ], result.projects.map { |p| p[:id] }
      # Nothing is written during inspection.
      assert_equal 0, AzureDevopsInstallation.count
    end

    test "complete entitles the application, confirms its access and records the binding" do
      stub_tenant
      stub_admin_probe
      stub_azure_token(tenant_id: @tenant, token: token_with_oid("9550df62-80e0-4551-821e-ba38e4a7e876"))
      stub_request(:post, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { isSuccess: true }.to_json)
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" } ] }.to_json)

      stub_service_hook_grant

      installation = @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"),
                                           project_ids: [ @project_id ])

      assert installation.active?
      assert_equal @company.id, installation.company_id
      assert_equal [ @project_id ], installation.allowed_project_ids
      assert_equal @actor.id, installation.approved_by_id
      # The object id came from the token's `oid` claim rather than from anyone
      # pasting it out of the portal.
      assert_equal "9550df62-80e0-4551-821e-ba38e4a7e876", installation.service_principal_object_id

      assert_requested(:post, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements}) do |req|
        body = JSON.parse(req.body)
        body.dig("accessLevel", "accountLicenseType") == "express" &&
          body.dig("servicePrincipal", "originId") == "9550df62-80e0-4551-821e-ba38e4a7e876" &&
          body["projectEntitlements"].first.dig("group", "groupType") == "projectContributor"
      end
    end

    # Entitlement is not always instant, and a binding recorded before the
    # application can actually read the project would fail on first use.
    test "a binding is not recorded while the application still cannot see the project" do
      stub_tenant
      stub_admin_probe
      stub_azure_token(tenant_id: @tenant, token: token_with_oid("oid-1"))
      stub_request(:post, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: "{}")
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { value: [] }.to_json)
      stub_service_hook_grant(descriptor: sp_descriptor("oid-1"))

      error = assert_raises(Error) do
        @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"),
                              project_ids: [ @project_id ])
      end
      assert_equal "entitlement_not_effective", error.code
      assert_not_equal "active", AzureDevopsInstallation.find_by(company: @company)&.status.to_s
    end

    # Another company's binding, or an earlier attempt, has already put the
    # application in the organization. Azure refuses the POST for it with a 200
    # and adds none of the project memberships, so they go onto the entitlement
    # it already has.
    test "an application already in the organization gets the chosen projects added to its entitlement" do
      member_id = SecureRandom.uuid
      stub_tenant
      stub_admin_probe
      stub_azure_token(tenant_id: @tenant, token: token_with_oid("9550df62-80e0-4551-821e-ba38e4a7e876"))
      stub_request(:post, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { isSuccess: false, servicePrincipalEntitlement: nil,
                           operationResult: { isSuccess: false, servicePrincipalId: member_id, result: nil,
                                              errors: [ { key: 5032, value: "The service principal already exists." } ] } }.to_json)
      stub_request(:patch, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements/#{member_id}})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { isSuccess: true,
                           operationResults: [ { isSuccess: true, errors: [], servicePrincipalId: member_id } ] }.to_json)
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" } ] }.to_json)
      stub_service_hook_grant

      installation = @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"),
                                           project_ids: [ @project_id ])

      assert installation.active?
      assert_equal [ @project_id ], installation.allowed_project_ids
      assert_requested(:patch, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements/#{member_id}}) do |req|
        operation = JSON.parse(req.body).first
        req.headers["Content-Type"] == "application/json-patch+json" &&
          operation["op"] == "add" && operation["path"] == "/projectEntitlements/#{@project_id}" &&
          operation.dig("value", "group", "groupType") == "projectContributor" &&
          operation.dig("value", "projectRef", "id") == @project_id
      end
    end

    # The connect screen used to say "try again shortly" whatever Azure had
    # answered, and a retry can never fix a refusal. And a project approved
    # before Azure confirmed access let the next attempt connect it on the
    # "already approved" shortcut, with no proof and no access.
    test "a refused project says Azure's reason and is not approved, so a retry still needs the proof" do
      member_id = SecureRandom.uuid
      payments = SecureRandom.uuid
      installation = create(:azure_devops_installation, :active, :approved, company: @company,
                            tenant_id: @tenant, organization_slug: "contoso",
                            client_id: "11111111-1111-1111-1111-111111111111", allowed_project_ids: [ @project_id ])
      stub_tenant
      stub_admin_probe
      stub_azure_token(tenant_id: @tenant, token: token_with_oid("9550df62-80e0-4551-821e-ba38e4a7e876"))
      # No usable id in the refusal, so the application names itself.
      stub_request(:post, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { isSuccess: false,
                           operationResult: { isSuccess: false, servicePrincipalId: "00000000-0000-0000-0000-000000000000",
                                              errors: [ { key: 5032, value: "The service principal already exists." } ] } }.to_json)
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/connectionData})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { authenticatedUser: { id: member_id, providerDisplayName: "Aixle" } }.to_json)
      stub_request(:patch, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements/#{member_id}})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { isSuccess: false,
                           operationResults: [ { isSuccess: false, servicePrincipalId: member_id,
                                                 errors: [ { key: 1, value: "You do not have permission to manage members of project Payments." } ] } ] }.to_json)
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" } ] }.to_json)
      stub_service_hook_grant

      error = assert_raises(Error) do
        @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"), project_ids: [ payments ])
      end

      assert_equal "entitlement_refused", error.code
      assert_match(/permission to manage members of project Payments/, error.message)
      assert_match(/Contributors group/, error.message)
      assert_equal [ @project_id ], installation.reload.allowed_project_ids
      assert_raises(ValidationFailed) { @onboarding.complete!(organization: "contoso", project_ids: [ payments ]) }
    end

    test "a project id that is not a GUID is refused before Azure is asked" do
      error = assert_raises(ValidationFailed) do
        @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"),
                              project_ids: [ "../accessLevel" ])
      end

      assert_match(/GUID/, error.message)
      assert_equal 0, AzureDevopsInstallation.count
    end

    # A token that administers the organization but cannot read its projects
    # used to verify happily and hand back an empty dropdown — nothing to pick
    # and nothing to explain. The scopes are invisible from our side, so the
    # error has to name the missing one.
    test "a token that cannot list projects says which scope is missing" do
      stub_tenant
      stub_admin_probe
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 401, headers: { "Content-Type" => "application/json" }, body: "{}")

      error = assert_raises(NotAuthorized) do
        @onboarding.inspect!(organization: "contoso", admin: AdminCredential.pat("admin-pat"))
      end

      assert_match(/Project and team \(read\)/, error.message)
      assert_equal 0, AzureDevopsInstallation.count
    end

    # Without this, the approved set could only ever be what the FIRST connection
    # chose: a company adding a second Azure project later was offered the old
    # list and nothing else. `complete!` could widen the installation all along —
    # nothing ever showed the wider list to pick from.
    test "an administrator token widens what an already-bound organization offers" do
      second = SecureRandom.uuid
      create(:azure_devops_installation, :active, :approved, company: @company,
             tenant_id: @tenant, organization_slug: "contoso", allowed_project_ids: [ @project_id ])
      stub_tenant
      stub_admin_probe
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects\?.*\$top})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" },
                                    { id: second, name: "Payments" } ] }.to_json)

      result = @onboarding.inspect!(organization: "contoso", admin: AdminCredential.pat("admin-pat"))

      assert result.already_bound
      assert_equal [ @project_id, second ].sort, result.projects.map { |p| p[:id] }.sort
      assert_equal "ada@contoso.com", result.identity
    end

    # == service hooks ==

    test "complete grants the application permission to manage its own Service Hooks" do
      stub_tenant
      stub_admin_probe
      stub_azure_token(tenant_id: @tenant, token: token_with_oid("9550df62-80e0-4551-821e-ba38e4a7e876"))
      stub_request(:post, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { isSuccess: true }.to_json)
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" } ] }.to_json)
      stub_service_hook_grant

      @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"),
                            project_ids: [ @project_id ])

      assert_requested(:post, %r{/_apis/accesscontrolentries/#{ServiceHookGrant::NAMESPACE_ID}}) do |req|
        body = JSON.parse(req.body)
        ace = body["accessControlEntries"].first
        body["token"] == "PublisherSecurity/#{@project_id}" &&
          # merge, so an organization that already set its own service hook
          # permissions keeps them.
          body["merge"] == true &&
          ace["descriptor"] == sp_descriptor &&
          # View (1) + Edit (2). Delete (4) is not granted: Azure's own
          # reference says Edit can already remove a subscription.
          ace["allow"] == 3 && ace["deny"] == 0
      end
    end

    # The grant is a convenience, not the connection. An organization that
    # refuses it still gets a working integration whose gates resolve through
    # the recovery sweep instead of through events.
    test "a refused Service Hooks grant does not fail the binding" do
      stub_tenant
      stub_admin_probe
      stub_azure_token(tenant_id: @tenant, token: token_with_oid("9550df62-80e0-4551-821e-ba38e4a7e876"))
      stub_request(:post, %r{#{ENTITLEMENTS}/contoso/_apis/serviceprincipalentitlements})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" }, body: { isSuccess: true }.to_json)
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" } ] }.to_json)
      stub_request(:get, %r{https://vssps.dev.azure.com/contoso/_apis/identities})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { descriptor: sp_descriptor } ] }.to_json)
      stub_request(:post, %r{/_apis/accesscontrolentries/#{ServiceHookGrant::NAMESPACE_ID}})
        .to_return(status: 403, headers: { "Content-Type" => "application/json" }, body: "{}")

      installation = @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"),
                                           project_ids: [ @project_id ])

      assert installation.active?
    end

    # == the second time ==

    test "an organization the company already holds needs no token at all" do
      bound = create(:azure_devops_installation, :active, :approved, company: @company,
                     tenant_id: @tenant, organization_slug: "contoso", allowed_project_ids: [ @project_id ])
      stub_tenant
      stub_azure_token(tenant_id: @tenant)
      stub_request(:get, %r{#{AZURE_API_HOST}/contoso/_apis/projects})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { value: [ { id: @project_id, name: "Customer Platform" },
                                    { id: SecureRandom.uuid, name: "Unapproved" } ] }.to_json)

      result = @onboarding.inspect!(organization: "contoso")

      assert result.already_bound
      # Still intersected with the approved scope — the binding does not widen
      # just because the application can see more.
      assert_equal [ @project_id ], result.projects.map { |p| p[:id] }
      assert_equal bound.id, @onboarding.complete!(organization: "contoso", project_ids: [ @project_id ]).id
    end

    test "approving a NEW project for a bound organization still needs a token" do
      create(:azure_devops_installation, :active, :approved, company: @company,
             tenant_id: @tenant, organization_slug: "contoso", allowed_project_ids: [ @project_id ])
      stub_tenant

      error = assert_raises(ValidationFailed) do
        @onboarding.complete!(organization: "contoso", project_ids: [ SecureRandom.uuid ])
      end
      assert_match(/sign in with Microsoft, or their personal access token/, error.message)
    end

    # The bind belongs to one company. Another company naming the same
    # organization gets no shortcut — it proves control itself or gets nothing.
    test "another company's binding does not let this company skip the proof" do
      create(:azure_devops_installation, :active, :approved, tenant_id: @tenant, organization_slug: "contoso")
      stub_tenant

      assert_raises(ValidationFailed) { @onboarding.inspect!(organization: "contoso") }
    end

    # == an organization connected through the customer's own app ==

    # Binding the shared app onto that row used to succeed, because a federated
    # row may change its client id, and left it federated with the shared app's
    # client id: every token exchange afterwards failed.
    test "the shared app cannot be bound onto an organization connected through the customer's own app" do
      federated = create(:azure_devops_installation, :federated, :active, :approved, company: @company,
                         tenant_id: @tenant, organization_slug: "contoso", allowed_project_ids: [ @project_id ])
      stub_tenant
      probe = stub_admin_probe

      [ -> { @onboarding.inspect!(organization: "contoso", admin: AdminCredential.pat("admin-pat")) },
        -> { @onboarding.complete!(organization: "contoso", admin: AdminCredential.pat("admin-pat"),
                                   project_ids: [ SecureRandom.uuid ]) } ].each do |attempt|
        error = assert_raises(ValidationFailed, &attempt)
        assert_match(/connected through your own Entra app. Choose "Your own Entra app"/, error.message)
      end

      assert_not_requested probe
      assert_equal [ federated.client_id, nil, "federated" ],
                   federated.reload.then { |row| [ row.client_id, row.app_config_key, row.credential_kind.to_s ] }
    end

    test "a federated organization with every chosen project approved is still returned without a token" do
      federated = create(:azure_devops_installation, :federated, :active, :approved, company: @company,
                         tenant_id: @tenant, organization_slug: "contoso", allowed_project_ids: [ @project_id ])
      stub_tenant

      assert_equal federated.id, @onboarding.complete!(organization: "contoso", project_ids: [ @project_id ]).id
    end

    # == signing in with Microsoft ==

    def signed_in(tid: @tenant, upn: "grace@contoso.com")
      payload = Base64.urlsafe_encode64({ tid: tid, upn: upn, oid: SecureRandom.uuid }.to_json, padding: false)
      AdminCredential.sign_in("header.#{payload}.signature")
    end

    test "a Microsoft sign-in proves control with its own token, and names who signed in" do
      stub_tenant
      probe = stub_admin_probe.with(headers: { "Authorization" => /\ABearer header\./ })
      stub_admin_project_list

      result = @onboarding.inspect!(organization: "contoso", admin: signed_in)

      assert_requested probe
      assert_equal [ "grace@contoso.com", [ @project_id ] ], [ result.identity, result.projects.pluck(:id) ]
    end

    test "a sign-in from another Microsoft directory proves nothing about this organization" do
      stub_tenant
      probe = stub_admin_probe

      error = assert_raises(NotAuthorized) do
        @onboarding.inspect!(organization: "contoso", admin: signed_in(tid: SecureRandom.uuid))
      end

      assert_match(/different Microsoft directory/, error.message)
      assert_not_requested probe
    end

    private

    # An app-only token is a JWT whose `oid` claim is the service principal's
    # object id in the issuing tenant. Only the payload segment is read.
    def token_with_oid(oid)
      payload = Base64.urlsafe_encode64({ oid: oid, tid: @tenant }.to_json, padding: false)
      "header.#{payload}.signature"
    end
  end
end
