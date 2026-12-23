# frozen_string_literal: true

# Integration test: exercises all combinations of agent types, container runtimes,
# strategies and modes through the real PhaseActivity → ContainerService → Strategy → Runtime stack.
#
# Mocks only the lowest level (see StubSupport):
#   Docker:     Docker::Image, Docker::Container (command-routed exec)
#   Kubernetes: core_client, traefik_client, exec_via_websocket (command-routed)
#   Traefik:    WebMock
#
# Each agent type gets realistic fixture data: auth configs, MITM logs, outputs.
#
# Combinations:
#   Agent strategies:  5 agents × 2 runtimes × 2 strategies × 2 modes = 40 tests
#   Tool execution:    4 variants (basic, with params, with files, with project) = 4 tests

require "test_helper"

class ContainerWorkflowIntegrationTest < ActiveSupport::TestCase
  # ===========================================================================
  # Agent strategy combinations (40 tests)
  # ===========================================================================

  AGENT_TYPES = %w[claude_code cursor_cli codex gemini_cli grok kiro_cli copilot_cli opencode].freeze
  CONTAINER_RUNTIMES = %w[docker kubernetes].freeze
  STRATEGIES = %w[auth_setup agent_session].freeze
  MODES = %w[interactive non_interactive].freeze

  AGENT_TYPES.each do |agent_type|
    CONTAINER_RUNTIMES.each do |container_runtime|
      STRATEGIES.each do |strategy|
        MODES.each do |mode|
          test "#{strategy} | #{agent_type} | #{container_runtime} | #{mode}" do
            Settings.stubs(:container_runtime).returns(container_runtime)
            runtime = stub_container_runtime(container_runtime, agent_type: agent_type)

            session = build_session(strategy, agent_type, mode)
            agent_lists_its_tools_on_launch(runtime, session)
            claude_login_lands_after_launch(runtime) if strategy == "auth_setup" && agent_type == "claude_code"
            state = run_phases_for_session(session)
            session.reload

            assert_equal "finished", session.state,
              "Expected finished, got #{session.state}. Error: #{session.error_message}"

            assert state[:image].present?, "Expected image in state"
            assert state[:container_id].present?, "Expected container_id in state"
            assert_equal :cleaned_up, state[:status]

            if strategy == "auth_setup"
              assert_auth_credential_saved(session, agent_type)
            end

            if strategy == "agent_session"
              assert_session_logs_collected(session, agent_type)
            end
          end
        end
      end
    end
  end

  # ===========================================================================
  # Tool execution (Docker only, 4 tests)
  # ===========================================================================

  test "tool_execution | basic command" do
    tool = create(:tool, scope: @project, command: "echo hello", docker_image: "alpine:latest")

    state = run_phases_for_tool(tool)

    assert state[:image].present?
    assert state[:container_id].present?
    assert_equal :cleaned_up, state[:status]
    assert_equal 0, state[:exit_code]
  end

  test "tool_execution | with parameters in command" do
    tool = create(:tool, scope: @project, command: "echo {{message}} > /workspace/out.txt",
                         docker_image: "python:3.12-slim")

    state = run_phases_for_tool(tool, parameters: { "message" => "hello world" })

    assert_equal 0, state[:exit_code]
    assert_equal :cleaned_up, state[:status]
  end

  test "tool_execution | with tool_files" do
    tool = create(:tool, scope: @project, command: "/bin/sh /workspace/scripts/run.sh",
                         docker_image: "node:20-slim")
    tool.tool_files.create!(path: "/workspace/scripts/run.sh", content: "#!/bin/sh\necho done")

    state = run_phases_for_tool(tool)

    assert_equal 0, state[:exit_code]
    assert_equal :cleaned_up, state[:status]
  end

  test "tool_execution | with project scope" do
    tool = create(:tool, scope: @project, command: "python run.py",
                         docker_image: "python:3.12-slim")

    state = run_phases_for_tool(tool, project: @project)

    assert_equal 0, state[:exit_code]
    assert_equal :cleaned_up, state[:status]
  end

  # ===========================================================================
  # Setup / Teardown
  # ===========================================================================

  setup do
    @company = create(:company, email_domain: "test.com")
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)

    stub_traefik_http
    stub_container_settings
    stub_vendor_usage_endpoints
  end

  teardown do
    cleanup_runtime_overrides
  end

  # A picker opened before the catalogue was read caches the adapter's fallback list. A
  # session's cleanup stores the catalogue without touching the login, so nothing else
  # drops that list, and the picker would offer Auto alone for an hour.
  test "a Copilot session stores the CLI's catalogue and drops a model list cached before it" do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    Settings.stubs(:container_runtime).returns("docker")
    stub_container_runtime("docker", agent_type: "copilot_cli")
    session = build_session("agent_session", "copilot_cli", "interactive")
    credential = AgentCredential.find_by!(user: @user, agent_type: "copilot_cli")
    Rails.cache.write(credential.models_cache_key, [ { model_id: "auto" } ])

    run_phases_for_session(session)

    assert_nil Rails.cache.read(credential.models_cache_key)
    assert_equal "claude-sonnet-5.5", credential.reload.metadata[Agents::CopilotCliAdapter::DEFAULT_MODEL_METADATA_KEY]
  end

  private

  # Cleanup refreshes the credential before collecting usage, so an adapter that prices
  # a session by asking its vendor (Cursor's dashboard) reaches the network in this
  # sweep with a token the fake runtime just handed it. Those calls are incidental
  # here — the subject is the container workflow, not the pricing arithmetic, which
  # each adapter's own test covers — so answer them with an empty result set.
  def stub_vendor_usage_endpoints
    stub_request(:post, "https://api2.cursor.sh/aiserver.v1.DashboardService/GetFilteredUsageEvents")
      .to_return(status: 200,
                 body: { "usageEventsDisplay" => [] }.to_json,
                 headers: { "Content-Type" => "application/json" })
  end

  # ---------------------------------------------------------------------------
  # Session helpers
  # ---------------------------------------------------------------------------

  def build_session(strategy, agent_type, mode)
    prompt = mode == "non_interactive" ? "do something" : nil

    case strategy
    when "auth_setup"
      create(:terminal_session, :auth_setup,
        user: @user, agent_type: agent_type, mode: mode,
        initial_prompt: prompt)
    when "agent_session"
      create(:agent_credential, user: @user, agent_type: agent_type)
      SessionContextService.stubs(:assemble_session_context)
      create(:terminal_session, :agent_session,
        user: @user, agent_type: agent_type, mode: mode,
        project: @project, initial_prompt: prompt)
    end
  end

  # The CLI lists its tools on the session MCP endpoint once it starts. Cursor's prompt
  # waits for that (AgentSessionStrategy#submit_prompt_once_tools_listed!).
  def agent_lists_its_tools_on_launch(runtime, session)
    runtime.on_next_exec("respawn-pane") { Sessions::ToolsListed.record!(session.reload) }
  end

  # The fake starts with the login already on disk, where the setup files seeded before
  # the launch would replace it. The CLI writes it once the user has signed in.
  def claude_login_lands_after_launch(runtime)
    path = "/home/claude/.claude.json"
    login = runtime.read_file(nil, path)
    runtime.on_next_exec("tmux send-keys -t agent claude") { runtime.write_file(nil, path, login) }
  end

  def run_phases_for_session(session)
    activity = Activities::Container::PhaseActivity.new
    state = {}

    %w[pull_image create_container start_container exec].each do |phase|
      input = Hashie::Mash.new(phase: phase, state: state, session_id: session.id)
      state = activity.run(input)
    end

    input = Hashie::Mash.new(phase: "cleanup", state: state, session_id: session.id)
    activity.run(input)
  end

  # ---------------------------------------------------------------------------
  # Tool helpers
  # ---------------------------------------------------------------------------

  def run_phases_for_tool(tool, parameters: {}, project: nil)
    Settings.stubs(:container_runtime).returns("docker")
    stub_container_runtime("docker", agent_type: "claude_code")

    activity = Activities::Container::PhaseActivity.new
    state = {}

    %w[pull_image create_container start_container exec].each do |phase|
      input = Hashie::Mash.new(
        phase: phase, state: state,
        tool_id: tool.id, parameters: parameters,
        project_id: project&.id, timeout: 10
      )
      state = activity.run(input)
    end

    input = Hashie::Mash.new(
      phase: "cleanup", state: state,
      tool_id: tool.id, parameters: parameters,
      project_id: project&.id, timeout: 10
    )
    activity.run(input)
  end

  # ---------------------------------------------------------------------------
  # Assertions
  # ---------------------------------------------------------------------------

  def assert_auth_credential_saved(session, agent_type)
    credential = AgentCredential.find_by(user_id: session.user_id, agent_type: agent_type)
    assert credential.present?, "Expected AgentCredential for #{agent_type}"
    data = credential.config_data
    assert_kind_of Hash, data, "Expected config_data to be a Hash"

    case agent_type
    when "claude_code"
      assert data["oauthAccount"].present?, "Expected oauthAccount in claude_code credential"
    when "cursor_cli"
      assert data["accessToken"].present?, "Expected accessToken in cursor_cli credential"
    when "codex"
      assert data["tokens"].present?, "Expected tokens in codex credential"
    when "gemini_cli"
      assert data["api_key"].present?, "Expected api_key in gemini_cli credential"
    when "grok"
      assert data.dig("auth", "https://accounts.x.ai/sign-in", "key").present?,
        "Expected the signed-in scope's token in grok credential"
    when "kiro_cli"
      # Kiro's login is a SQLite database, persisted as an opaque base64 blob that has
      # to survive the round trip byte for byte.
      assert data["state_b64"].present?, "Expected state_b64 in kiro_cli credential"
      assert Base64.strict_decode64(data["state_b64"]).start_with?(Agents::KiroCliAdapter::SQLITE_MAGIC),
        "Expected the stored kiro_cli blob to decode back to a SQLite database"
    when "copilot_cli"
      # Only the token and its account are kept out of config.json, never the CLI's state.
      assert_equal %w[host kind login source token], data.keys.sort
      assert_equal "octocat", data["login"]
    when "opencode"
      assert_equal "anthropic", data["integrationID"]
      assert_equal "key", data.dig("value", "type")
    end
  end

  def assert_session_logs_collected(session, agent_type)
    return if agent_type == "gemini_cli"

    logs = session.session_logs.reload
    assert logs.any?, "Expected session logs for #{agent_type} agent_session"
  end
end
