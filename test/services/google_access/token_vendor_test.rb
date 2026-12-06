# frozen_string_literal: true

require "test_helper"

module GoogleAccess
  class TokenVendorTest < ActiveSupport::TestCase
    setup do
      @world = google_step_session
      @sts = stub_google_sts_client!
      @runtime = stub_container_runtime
    end

    test "an attached role is exchanged with a token naming the step, and the exchange is recorded" do
      issuance = vendor.call

      (_, federated), (_, account) = @sts.calls
      assert_equal @world[:role].workload_identity_provider, federated[:provider]
      assert_equal @world[:role].service_account_email, account[:service_account_email]
      assert_equal @world[:role].scopes, account[:scopes]
      assert_equal 3600, account[:lifetime_seconds]

      payload = JWT.decode(federated[:subject_token], nil, false).first
      assert_equal "workflow:#{@world[:workflow].id}:step:#{@world[:step].id}", payload["sub"]
      assert_equal OidcIssuer.integration_url(@world[:integration]), payload["iss"]
      assert_equal @world[:role].audience, payload["aud"]
      assert_equal({ "flow_kind" => "workflow", "flow_workflow" => @world[:workflow].id.to_s,
                     "flow_project" => @world[:project].id.to_s, "flow_session" => @world[:session].id.to_s,
                     "flow_user" => @world[:user].id.to_s,
                     "flow_run" => @world[:session].step_run.workflow_run_id.to_s },
                   payload.slice(*Token::CLAIMS))

      assert_equal payload["sub"], issuance.subject
      assert_equal payload["jti"], issuance.jti
      assert_equal @world[:role].service_account_email, issuance.account_email
      assert_equal @world[:user], issuance.user
      assert_equal @world[:session].step_run, issuance.step_run
    end

    test "a draft's test run is named by its source workflow, apart from the workflow itself" do
      draft = create(:workflow, scope: @world[:project], draft_of: @world[:workflow])
      @world[:step].update!(workflow: draft)

      vendor.call

      payload = JWT.decode(@sts.calls.first.last[:subject_token], nil, false).first
      assert_equal "draft", payload["flow_kind"]
      assert_equal "draft-#{@world[:workflow].id}", payload["flow_workflow"]
    end

    test "the answer is the metadata server's token document" do
      doc = JSON.parse(vendor.to_token_json)

      assert_equal GoogleCredentialIssuance.last.access_token, doc["access_token"]
      assert_equal "Bearer", doc["token_type"]
      assert_includes 3590..3600, doc["expires_in"]
    end

    test "a token is handed out again until it is close to expiring" do
      first = vendor.call

      assert_equal first, vendor.call
      assert_equal 2, @sts.calls.size

      travel_to(first.expires_at - TokenVendor::REFRESH_SKEW + 1.second) do
        assert_not_equal first, vendor.call
      end
      assert_equal 4, @sts.calls.size
    end

    test "the token joins the session's redaction list before it leaves" do
      token = vendor.call.access_token
      list = @runtime.fs[Sessions::SecretRegistry::LIST_PATH].lines.map { |line| Base64.decode64(line.strip) }

      assert_includes Sessions::SecretRedactor.secret_values_for(@world[:session]), token
      assert_includes list, token
    end

    test "nothing is returned when log redaction cannot be armed" do
      @runtime.fail_write(Sessions::SecretRegistry::LIST_PATH)

      assert_raises(ProviderError) { vendor.call }
    end

    test "a role that is not attached to the step, or not known, is refused" do
      world = google_step_session(attach: false)

      assert_raises(NotEntitledError) { TokenVendor.new(session: world[:session], role_name: "reports").call }
      assert_raises(NotEntitledError) { TokenVendor.new(session: @world[:session], role_name: "other").call }
      assert_empty @sts.calls
    end

    test "a session that is not a workflow step is refused" do
      @world[:session].update!(session_type: "agent_session")

      assert_raises(NotEntitledError) { vendor.call }
    end

    test "a disconnected integration gets nothing" do
      @world[:integration].update!(status: "inactive")

      assert_raises(NotEntitledError) { vendor.call }
      assert_empty @sts.calls
    end

    test "a role attached to the workflow's base list reaches every step" do
      @world[:step].update!(google_role_ids: [])
      @world[:workflow].update!(config: @world[:workflow].config.merge("base_google_role_ids" => [ @world[:role].id ]))

      assert_equal @world[:role], vendor.call.google_role
    end

    test "inheriting every project resource does not hand out roles" do
      @world[:step].update!(google_role_ids: [])
      @world[:workflow].update!(config: @world[:workflow].config.merge("inherit_all_project_resources" => true))

      assert_raises(NotEntitledError) { vendor.call }
    end

    test "a refused binding says which member to grant, and nothing is recorded" do
      @sts.raise_on = { service_account_token: TrustError.new("Permission 'iam.serviceAccounts.getAccessToken' denied",
                                                              google_code: "PERMISSION_DENIED") }

      error = assert_raises(TrustError) { vendor.call }

      assert_equal "PERMISSION_DENIED", error.google_code
      assert_includes error.message, @world[:role].principal_set("kind", "workflow")
      assert_includes error.message, @world[:role].principal_set("workflow", @world[:workflow].id)
      assert_includes error.message, "Google said: Permission 'iam.serviceAccounts.getAccessToken' denied"
      assert_equal 0, GoogleCredentialIssuance.count
    end

    private

    def vendor
      TokenVendor.new(session: @world[:session], role_name: "reports")
    end
  end
end
