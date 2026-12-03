# frozen_string_literal: true

require "test_helper"

module AzureDevops
  # Editing which Azure projects a connection covers, in place. IntegrationService,
  # CredentialProvider and Client are real; Azure is WebMock-stubbed, so these stubs
  # are this flow's contract (docs/testing.md R4).
  class IntegrationServiceTest < ActiveSupport::TestCase
    setup do
      with_azure_devops_enabled
      @first = SecureRandom.uuid
      @second = SecureRandom.uuid
      @integration = create(:integration, :azure_devops, :active, azure_project_id: @first)
      @installation = @integration.azure_devops_installation
      @installation.update!(allowed_project_ids: [ @first, @second ])
      stub_azure_token(tenant_id: @installation.tenant_id)
      @service = IntegrationService.new(company: @integration.company, connected_by: @integration.connected_by,
                                        project: @integration.project)
    end

    def stub_project(id, name, status: 200)
      stub_request(:get, %r{/_apis/projects/#{id}}).to_return(
        status: status, headers: { "Content-Type" => "application/json" }, body: { id: id, name: name }.to_json
      )
    end

    def repository_in(project_id, name, project_name: "Payments")
      create(:repository, :azure_devops, integration: @integration, scope: @integration.project,
                                         external_project_id: project_id,
                                         full_name: "azure_devops:#{@installation.organization_slug}/#{project_name}/#{name}")
    end

    test "an approved project is added in place, verified, named, and given a tracker" do
      repository = create(:repository, :azure_devops, integration: @integration, scope: @integration.project)
      read = stub_project(@second, "Payments")

      result = @service.update_projects(@integration, azure_project_ids: [ @first, @second ])

      @integration.reload
      assert_requested read
      assert_equal [ [ @second ], [] ], result.values_at(:added, :removed)
      assert_equal [ @first, @second ], @integration.azure_project_ids
      assert_equal({ @first => "Customer Platform", @second => "Payments" }, @integration.azure_project_names)
      assert_equal "#{@installation.organization_slug} (2 projects)", @integration.name
      assert Repository.exists?(repository.id)
      assert_equal [ @first, @second ].sort, @integration.project_trackers.attached.pluck(:external_scope_id).sort
    end

    # Widening the approved set is the same act as establishing it, so it needs an
    # administrator (Onboarding#complete!) — a project member cannot do it by naming an id.
    test "a project the organization has not approved is refused before Azure is asked" do
      unapproved = SecureRandom.uuid

      error = assert_raises(IntegrationService::ConfigurationError) do
        @service.update_projects(@integration, azure_project_ids: [ @first, unapproved ])
      end

      assert_match(/not approved for #{@installation.organization_slug} yet/, error.message)
      assert_not_requested :get, %r{/_apis/projects/}
      assert_equal [ @first ], @integration.reload.azure_project_ids
    end

    test "a project the connection cannot read is refused and nothing changes" do
      stub_project(@second, "Payments", status: 403)

      error = assert_raises(IntegrationService::ConfigurationError) do
        @service.update_projects(@integration, azure_project_ids: [ @first, @second ])
      end

      assert_match(/Azure refused a project being added/, error.message)
      assert_equal [ @first ], @integration.reload.azure_project_ids
      assert_empty @integration.project_trackers
    end

    test "choosing no project is refused" do
      error = assert_raises(IntegrationService::ConfigurationError) do
        @service.update_projects(@integration, azure_project_ids: [])
      end

      assert_match(/at least one Azure project/, error.message)
    end

    # A repository left in a project the connection no longer covers fails every
    # later call and every save (Repository#azure_identity_is_complete).
    test "a project still holding repositories is not removed, and the message names them and their workflows" do
      covering_both
      repository = repository_in(@second, "web")
      create(:workflow, scope: @integration.project, name: "Ship it",
                        config: { "base_repository_ids" => [ repository.id ] })

      error = assert_raises(IntegrationService::ConfigurationError) do
        @service.update_projects(@integration, azure_project_ids: [ @first ])
      end

      assert_equal "Payments is still used by repository web (Payments) and workflow Ship it. " \
                   "Remove those first, then the project.", error.message
      assert_equal [ @first, @second ], @integration.reload.azure_project_ids
    end

    test "a project an enabled Boards trigger listens to is not removed" do
      covering_both
      tracker = create(:project_tracker, integration: @integration, external_scope_id: @second, name: "Payments")
      create(:trigger_binding, project: @integration.project, created_by: @integration.connected_by,
                               workflow: create(:workflow, scope: @integration.project, name: "Triage"),
                               event_type: "tracker.issue.created", project_tracker: tracker)

      error = assert_raises(IntegrationService::ConfigurationError) do
        @service.update_projects(@integration, azure_project_ids: [ @first ])
      end

      assert_match(/\APayments is still used by the Boards triggers of Triage\./, error.message)
    end

    test "removing a project deletes its Service Hooks in Azure and here, and detaches its tracker" do
      covering_both
      kept_tracker = create(:project_tracker, integration: @integration, external_scope_id: @first)
      gone_tracker = create(:project_tracker, integration: @integration, external_scope_id: @second, name: "Payments")
      kept = create(:azure_devops_subscription, integration: @integration, azure_project_id: @first,
                                                azure_subscription_id: "sub-kept")
      create(:azure_devops_subscription, integration: @integration, azure_project_id: @second,
                                         azure_subscription_id: "sub-gone")
      deleted = stub_request(:delete, %r{/_apis/hooks/subscriptions/sub-gone}).to_return(status: 204, body: "")

      result = @service.update_projects(@integration, azure_project_ids: [ @first ])

      assert_equal [ [], [ @second ] ], result.values_at(:added, :removed)
      assert_requested deleted
      assert_not_requested :delete, %r{/_apis/hooks/subscriptions/sub-kept}
      assert_equal [ kept.id ], @integration.azure_devops_subscriptions.reload.ids
      assert_equal [ "active", "detached" ], [ kept_tracker.reload.status.to_s, gone_tracker.reload.status.to_s ]
      assert_equal [ @first ], @integration.reload.azure_project_ids
      assert_equal "#{@installation.organization_slug}/Customer Platform", @integration.name
    end

    # A detached tracker comes back only through Attach again on the Trackers page,
    # as for every other provider: it may have been detached by hand.
    test "adding a removed project back keeps its detached tracker rather than making another" do
      tracker = create(:project_tracker, :detached, integration: @integration, external_scope_id: @second)
      stub_project(@second, "Payments")

      @service.update_projects(@integration, azure_project_ids: [ @first, @second ])

      assert tracker.reload.detached?
      assert_equal 1, @integration.project_trackers.where(external_scope_id: @second).count
    end

    test "an added project gets its Service Hooks, and the result says how they went" do
      with_azure_devops_enabled(webhook_base_url: "https://aixle.test")
      stub_project(@second, "Payments")
      stub_request(:post, %r{/_apis/hooks/subscriptions})
        .to_return(status: 200, headers: { "Content-Type" => "application/json" },
                   body: { id: SecureRandom.uuid, status: "enabled" }.to_json)

      result = @service.update_projects(@integration, azure_project_ids: [ @first, @second ])

      assert_equal [], result.dig(:service_hooks, :undelivered)
      assert_equal AzureDevopsSubscription::GATE_EVENT_TYPES.sort,
                   @integration.azure_devops_subscriptions.where(azure_project_id: @second).pluck(:event_type).sort
    end

    test "an app connection offers the approved projects the application can reach" do
      stub_request(:get, %r{/_apis/projects\?}).to_return(
        status: 200, headers: { "Content-Type" => "application/json" },
        body: { value: [ { id: @first, name: "Customer Platform" }, { id: @second, name: "Payments" },
                         { id: SecureRandom.uuid, name: "Not approved" } ] }.to_json
      )

      assert_equal [ { id: @first, name: "Customer Platform" }, { id: @second, name: "Payments" } ],
                   @service.available_projects(@integration)
    end

    # PAT mode has no approved set: the token owner's own access is the boundary,
    # and every call carries the token, never an Entra bearer.
    test "a token connection offers and adds any project its token can read" do
      with_azure_devops_enabled(pat_mode: true)
      integration = create(:integration, :azure_devops_pat, :active, azure_project_id: @first)
      basic = "Basic #{Base64.strict_encode64(":#{integration.azure_personal_access_token}")}"
      stub_request(:get, %r{/_apis/projects\?}).with(headers: { "Authorization" => basic }).to_return(
        status: 200, headers: { "Content-Type" => "application/json" },
        body: { value: [ { id: @first, name: "Customer Platform" }, { id: @second, name: "Payments" } ] }.to_json
      )
      stub_request(:get, %r{/_apis/projects/#{@second}}).with(headers: { "Authorization" => basic }).to_return(
        status: 200, headers: { "Content-Type" => "application/json" }, body: { id: @second, name: "Payments" }.to_json
      )
      service = IntegrationService.new(company: integration.company, connected_by: integration.connected_by,
                                       project: integration.project)

      assert_equal [ @first, @second ], service.available_projects(integration).pluck(:id)
      service.update_projects(integration, azure_project_ids: [ @first, @second ])

      assert_equal [ @first, @second ], integration.reload.azure_project_ids
    end

    # The customer's own Entra app: what widens its approved set is the setup
    # script and FederatedOnboarding, never Aixle's administrator sign-in.
    test "a project a federated app was not approved for points at the setup script" do
      federated

      error = assert_raises(IntegrationService::ConfigurationError) do
        @service.update_projects(@integration, azure_project_ids: [ @first, SecureRandom.uuid ])
      end

      assert_match(/not approved for #{@installation.organization_slug} yet\. .*runs the setup script/, error.message)
    end

    test "a federated connection removes a project's Service Hooks with its own app and detaches its tracker" do
      federated
      covering_both
      tracker = create(:project_tracker, integration: @integration, external_scope_id: @second, name: "Payments")
      create(:azure_devops_subscription, integration: @integration, azure_project_id: @second,
                                         azure_subscription_id: "sub-gone")
      deleted = stub_request(:delete, %r{/_apis/hooks/subscriptions/sub-gone}).to_return(status: 204, body: "")

      @service.update_projects(@integration, azure_project_ids: [ @first ])

      assert_requested deleted
      assert_empty @integration.azure_devops_subscriptions.reload
      assert tracker.reload.detached?
      assert_equal [ @first ], @integration.reload.azure_project_ids
    end

    private

    def federated
      with_azure_devops_enabled(federation: true)
      @installation.update_columns(credential_kind: "federated", app_config_key: nil)
    end

    def covering_both
      settings = @integration.settings.except("azure_project_id", "azure_project_name")
      @integration.update!(settings: settings.merge(
        "azure_project_ids" => [ @first, @second ],
        "azure_project_names" => { @first => "Customer Platform", @second => "Payments" }
      ))
    end
  end
end
