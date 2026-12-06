# frozen_string_literal: true

require "test_helper"

module AzureAccess
  # What reaches a step's container: the vending env shared with AWS and Google roles, the helper
  # the platform writes, and the roles named in the context file.
  class SessionSetupTest < ActiveSupport::TestCase
    setup do
      @world = azure_step_session
      @session = @world[:session]
      Rails.logger.stubs(:info)
    end

    test "a step with a role gets the vending env; a session without one gets none" do
      env = SessionSetup.container_env(@session, url: "http://127.0.0.1:7690/cloud-credentials")

      assert_equal "http://127.0.0.1:7690/cloud-credentials", env["AIXLE_CLOUD_CREDENTIALS_URL"]
      assert_equal CloudAuth::SessionKey.generate(@session), env["AIXLE_CLOUD_KEY"]

      bare = create(:terminal_session, :running, user: @world[:user], project: @world[:project])
      assert_empty SessionSetup.container_env(bare, url: "http://platform/cloud/aws/credentials")
    end

    test "nothing is delivered while the integration is disconnected" do
      @world[:integration].update!(status: "inactive")

      assert_empty SessionSetup.roles(@session)
    end

    test "an assembly writes the helper and names the roles in the context file" do
      runtime = ContainerRuntime::FakeRuntime.new(agent_type: "claude_code")
      credential = create(:agent_credential, user: @world[:user], company: @world[:company], agent_type: "claude_code")

      SessionContextService.new("ctr1", @session, runtime: runtime).assemble(credential: credential)

      assert_equal Rails.root.join("docker/base/cloud/aixle-azure-token").read, runtime.fs[SessionSetup::HELPER]
      context = runtime.fs.find { |path, _| path.end_with?("CLAUDE.md") }&.last.to_s
      assert_includes context, "## Azure access"
      assert_includes context, "| `ops` | `#{@world[:role].tenant_id}` | `#{@world[:role].client_id}` | — |"
      assert_includes context, "#{SessionSetup::HELPER} --role ops --env"
    end

    test "a session with no Azure role gets no helper and no section" do
      @world[:step].update!(azure_role_ids: [])
      runtime = ContainerRuntime::FakeRuntime.new(agent_type: "claude_code")
      credential = create(:agent_credential, user: @world[:user], company: @world[:company], agent_type: "claude_code")

      SessionContextService.new("ctr1", @session.reload, runtime: runtime).assemble(credential: credential)

      assert_nil runtime.fs[SessionSetup::HELPER]
      context = runtime.fs.find { |path, _| path.end_with?("CLAUDE.md") }&.last.to_s
      assert_not_includes context, "## Azure access"
    end
  end
end
