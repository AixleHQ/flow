# frozen_string_literal: true

require "test_helper"

class SessionConfigResolverTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
  end

  # --- Session Type Detection ---

  test "standalone session type when no step_run" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    result = SessionConfigResolver.resolve(session)

    assert_equal :standalone, result[:session_type]
  end

  test "workflow session type when step_run present without board_task" do
    session = build_workflow_session

    result = SessionConfigResolver.resolve(session)

    assert_equal :workflow, result[:session_type]
  end

  test "board_triggered session type when step_run and board_task present" do
    session = build_board_triggered_session

    result = SessionConfigResolver.resolve(session)

    assert_equal :board_triggered, result[:session_type]
  end

  # --- Return Structure ---

  test "result contains all required keys" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    result = SessionConfigResolver.resolve(session)

    expected_keys = %i[session_type agent_runtime configured_agent_id tool_ids skill_ids
                       mcp_server_ids config_item_ids repository_ids input_asset_ids mode]
    expected_keys.each do |key|
      assert result.key?(key), "Missing key: #{key}"
    end
  end

  # --- Standalone Pass-through ---

  test "standalone session returns agent_type as agent_runtime" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project,
      agent_type: "gemini_cli")

    result = SessionConfigResolver.resolve(session)

    assert_equal "gemini_cli", result[:agent_runtime]
  end

  test "standalone session returns configured_agent_id" do
    agent = Agent.create!(name: "test_agent", title: "Test Agent", persona: "A persona", scope: @project)
    session = create(:terminal_session, :agent_session, user: @user, project: @project,
      configured_agent: agent)

    result = SessionConfigResolver.resolve(session)

    assert_equal agent.id, result[:configured_agent_id]
  end

  test "standalone session returns mode" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project,
      mode: "non_interactive", initial_prompt: "test")

    result = SessionConfigResolver.resolve(session)

    assert_equal "non_interactive", result[:mode]
  end

  test "standalone session returns tool_ids from association" do
    tool = create(:tool, scope: @project)
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.tools << tool

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:tool_ids], tool.id
  end

  test "standalone session returns skill_ids from association" do
    skill = create(:skill, scope: @project)
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.skills << skill

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:skill_ids], skill.id
  end

  # --- Workflow Resolution (stub level for 29.1) ---

  test "workflow session returns step tool_ids" do
    tools = project_tools(2)
    session = build_workflow_session(step_tool_ids: tools)

    result = SessionConfigResolver.resolve(session)

    assert_equal tools, result[:tool_ids]
  end

  test "workflow session returns agent_runtime from workflow_run" do
    session = build_workflow_session(agent_runtime: "codex")

    result = SessionConfigResolver.resolve(session)

    assert_equal "codex", result[:agent_runtime]
  end

  test "a workflow step that pins no runtime starts on the first in the owner's order that can run" do
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code",
                              quota_exhausted_until: 1.hour.from_now)
    create(:agent_credential, user: @user, company: @company, agent_type: "codex")
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")
    session = build_workflow_session(agent_runtime: nil)

    breakdown = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal "codex", breakdown[:agent_runtime]
    assert_equal "runtime_order", breakdown[:agent_runtime_source]
  end

  # An explicit runtime is the runtime: the order and its pass-over apply only to a
  # step and a run that name none (docs/design/runtime-order.md).
  test "a runtime the step pins, or the run was started on, is used even when it cannot start" do
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code",
                              quota_exhausted_until: 1.hour.from_now)
    create(:agent_credential, user: @user, company: @company, agent_type: "codex", status: :error)
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")

    pinned = SessionConfigResolver.resolve_with_breakdown(
      build_workflow_session(agent_runtime: "codex", step_required_agent_runtime: "claude_code")
    )
    picked = SessionConfigResolver.resolve_with_breakdown(build_workflow_session(agent_runtime: "codex"))

    assert_equal [ "claude_code", "step_required" ], pinned.values_at(:agent_runtime, :agent_runtime_source)
    assert_equal [ "codex", "run_override" ], picked.values_at(:agent_runtime, :agent_runtime_source)
  end

  test "a standalone session runs on the runtime it was opened with, even one that cannot start" do
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code",
                              quota_exhausted_until: 1.hour.from_now)
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")
    session = create(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "claude_code")

    assert_equal "claude_code", SessionConfigResolver.resolve(session)[:agent_runtime]
  end

  test "workflow session falls back to claude_code when no agent_runtime" do
    session = build_workflow_session(agent_runtime: nil)

    result = SessionConfigResolver.resolve(session)

    assert_equal "claude_code", result[:agent_runtime]
  end

  test "workflow session returns step agent_id as configured_agent_id" do
    agent = Agent.create!(name: "test_agent", title: "Test Agent", persona: "A persona", scope: @project)
    session = build_workflow_session(step_agent: agent)

    result = SessionConfigResolver.resolve(session)

    assert_equal agent.id, result[:configured_agent_id]
  end

  test "workflow session resolves mode from workflow_run" do
    session = build_workflow_session(run_mode: "non_interactive")

    result = SessionConfigResolver.resolve(session)

    assert_equal "non_interactive", result[:mode]
  end

  test "workflow session resolves mode interactive by default" do
    session = build_workflow_session(run_mode: "interactive")

    result = SessionConfigResolver.resolve(session)

    assert_equal "interactive", result[:mode]
  end

  test "workflow session resolves repositories chosen on the run" do
    repo = create_project_repository
    session = build_workflow_session(run_repository_ids: [ repo.id ])

    result = SessionConfigResolver.resolve(session)

    assert_equal [ repo.id ], result[:repository_ids]
  end

  test "workflow session resolves repositories chosen on the workflow" do
    repo = create_project_repository
    session = build_workflow_session(workflow_config: { "base_repository_ids" => [ repo.id ] })

    result = SessionConfigResolver.resolve(session)

    assert_equal [ repo.id ], result[:repository_ids]
  end

  test "workflow session resolves repositories chosen on the step" do
    repo = create_project_repository
    session = build_workflow_session(step_repository_ids: [ repo.id ])

    result = SessionConfigResolver.resolve(session)

    assert_equal [ repo.id ], result[:repository_ids]
  end

  test "workflow session unions the repositories chosen at every level" do
    run_repo = create_project_repository
    base_repo = create_project_repository
    step_repo = create_project_repository
    session = build_workflow_session(
      run_repository_ids: [ run_repo.id ],
      workflow_config: { "base_repository_ids" => [ base_repo.id ] },
      step_repository_ids: [ step_repo.id ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ run_repo.id, base_repo.id, step_repo.id ].sort, result[:repository_ids].sort
  end

  test "a deleted repository is no longer the step's choice, so the project-wide fallback applies" do
    deleted = create_project_repository
    other = create_project_repository
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true },
      step_repository_ids: [ deleted.id ]
    )

    deleted.destroy!

    assert_equal [ other.id ], SessionConfigResolver.resolve(session)[:repository_ids]
  end

  # The whole point of choosing a repository is to get THAT repository. Adding the
  # project's other repositories on top would make the choice meaningless.
  test "an explicit choice narrows instead of adding to the project-wide fallback" do
    chosen = create_project_repository
    create_project_repository # also in the project, must not be mounted

    session = build_workflow_session(
      step_repository_ids: [ chosen.id ],
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ chosen.id ], result[:repository_ids]
  end

  # A scheduled run has no board task. It used to get nothing at all, which is the
  # bug this replaces: what a step needs does not depend on what started the run.
  test "a run with no board task still falls back to the project repositories" do
    repo = create_project_repository
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:repository_ids], repo.id
  end

  test "board_triggered session falls back to project repositories when nothing is chosen" do
    repo = create_project_repository
    session = build_board_triggered_session(
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:repository_ids], repo.id
  end

  test "workflow session mounts nothing when no level chooses and inherit_all is off" do
    create_project_repository
    session = build_workflow_session(workflow_config: { "inherit_all_project_resources" => false })

    result = SessionConfigResolver.resolve(session)

    assert_equal [], result[:repository_ids]
  end

  test "repository breakdown records which level supplied the repositories" do
    base_repo = create_project_repository
    step_repo = create_project_repository
    session = build_workflow_session(
      workflow_config: { "base_repository_ids" => [ base_repo.id ] },
      step_repository_ids: [ step_repo.id ]
    )

    breakdown = SessionConfigResolver.resolve_with_breakdown(session)[:repositories]

    assert_equal [ base_repo.id ], breakdown[:from_workflow_base]
    assert_equal [ step_repo.id ], breakdown[:from_step]
    assert_equal [], breakdown[:from_project_fallback]
  end

  test "workflow session returns input_asset_ids from workflow_run" do
    run_a, run_b = project_assets(2)
    session = build_workflow_session(run_input_asset_ids: [ run_a, run_b ])

    result = SessionConfigResolver.resolve(session)

    assert_equal [ run_a, run_b ], result[:input_asset_ids]
  end

  # === Story 29.2: Additive Resource Resolution ===

  test "workflow session merges workflow base + step tools" do
    first, second, third = project_tools(3)
    session = build_workflow_session(
      workflow_config: { "base_tool_ids" => [ first, second ] },
      step_tool_ids: [ second, third ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ first, second, third ], result[:tool_ids].sort
  end

  test "workflow session merges workflow base + step skills" do
    base, own = Array.new(2) { create(:skill, scope: @project).id }
    session = build_workflow_session(
      workflow_config: { "base_skill_ids" => [ base ] },
      step_skill_ids: [ own ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ base, own ], result[:skill_ids].sort
  end

  test "workflow session returns workflow base mcp when step has none" do
    server = create(:mcp_server, scope: @project).id
    session = build_workflow_session(
      workflow_config: { "base_mcp_server_ids" => [ server ] },
      step_mcp_server_ids: []
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ server ], result[:mcp_server_ids]
  end

  test "workflow session returns step tools when no workflow base" do
    tools = project_tools(1)
    session = build_workflow_session(step_tool_ids: tools)

    result = SessionConfigResolver.resolve(session)

    assert_equal tools, result[:tool_ids]
  end

  # === Story 29.3: Workflow inherit_all_project_resources ===

  test "inherit_all adds project tools to resolution" do
    project_tool = create(:tool, scope: @project)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true, "base_tool_ids" => [] },
      step_tool_ids: []
    )

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:tool_ids], project_tool.id
  end

  test "inherit_all false excludes project tools" do
    picked, = project_tools(2)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => false },
      step_tool_ids: [ picked ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ picked ], result[:tool_ids]
  end

  test "inherit_all adds project skills" do
    project_skill = create(:skill, scope: @project)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:skill_ids], project_skill.id
  end

  test "inherit_all adds project mcp_servers" do
    project_mcp = create(:mcp_server, scope: @project)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:mcp_server_ids], project_mcp.id
  end

  test "inherit_all default is false when missing from config" do
    workflow = create(:workflow, :with_project_scope, config: {})

    # The documented contract is exactly `false`, not merely falsy (nil).
    assert_equal false, workflow.inherit_all_project_resources # rubocop:disable Minitest/RefuteFalse
  end

  test "inherit_all with step tools are additive" do
    project_tool = create(:tool, scope: @project)
    platform_tool = create(:tool, :system)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true },
      step_tool_ids: [ platform_tool.id ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:tool_ids], project_tool.id
    assert_includes result[:tool_ids], platform_tool.id
  end

  # === Config items: additive cascade (spec-session-config-item-access) ===

  test "standalone session returns config_item_ids from association" do
    item = create(:config_item, scope: @project)
    session = create(:terminal_session, :agent_session, user: @user, project: @project,
                                                        config_items: [ item ])

    result = SessionConfigResolver.resolve(session)

    assert_equal [ item.id ], result[:config_item_ids]
  end

  test "standalone session with nothing attached resolves to no config items" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    assert_empty SessionConfigResolver.resolve(session)[:config_item_ids]
  end

  test "workflow session merges workflow base + step config items" do
    base = create(:config_item, scope: @project, name: "BASE_KEY")
    step_item = create(:config_item, :secret, scope: @project, name: "STEP_KEY")
    session = build_workflow_session(
      workflow_config: { "base_config_item_ids" => [ base.id ] },
      step_config_item_ids: [ step_item.id ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ base.id, step_item.id ].sort, result[:config_item_ids].sort
  end

  test "inherit_all adds project config items" do
    project_item = create(:config_item, scope: @project, name: "PROJECT_KEY")
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true }
    )

    assert_includes SessionConfigResolver.resolve(session)[:config_item_ids], project_item.id
  end

  test "inherit_all false excludes project config items" do
    create(:config_item, scope: @project, name: "PROJECT_KEY")
    step_item = create(:config_item, scope: @project, name: "STEP_KEY")
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => false },
      step_config_item_ids: [ step_item.id ]
    )

    assert_equal [ step_item.id ], SessionConfigResolver.resolve(session)[:config_item_ids]
  end

  test "an attached MCP server attaches the config items its values reference" do
    referenced = create(:config_item, :secret, scope: @project, name: "SERVER_TOKEN")
    create(:config_item, :secret, scope: @project, name: "NOT_REFERENCED")
    server = create(:mcp_server, scope: @project, headers: { "Authorization" => "Bearer config_item:SERVER_TOKEN" })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, mcp_servers: [ server ])

    resolver = SessionConfigResolver.new(session)

    assert_equal [ referenced.id ], resolver.resolve_config_item_ids
    assert_equal [ referenced.id ], SessionConfigResolver.resolve_with_breakdown(session)[:config_items][:from_mcp_servers]
    assert_includes Sessions::SecretRedactor.secret_values_for(session), referenced.decrypted_value
  end

  test "an item only a proxied server references stays with Flow, out of the agent's reach" do
    Settings.mcp.stubs(:proxy_url).returns("http://mcp-proxy:8080/mcp/proxy")
    remote_token = create(:config_item, :secret, scope: @project, name: "REMOTE_TOKEN")
    local_token = create(:config_item, :secret, scope: @project, name: "LOCAL_TOKEN")
    remote = create(:mcp_server, :custom, transport: "http", url: "https://tracker.example.com/mcp", scope: @project,
                                          headers: { "Authorization" => "Bearer config_item:REMOTE_TOKEN" })
    local = create(:mcp_server, :custom, :stdio_transport, scope: @project, command: "npx",
                                                           args: [ "-y", "local-mcp-server@1.4.0" ],
                                                           env: { "TOKEN" => "config_item:LOCAL_TOKEN" })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, mcp_servers: [ remote, local ])

    resolver = SessionConfigResolver.new(session)

    assert_equal [ local_token.id, remote_token.id ].sort, resolver.resolve_config_item_ids.sort
    assert_equal [ local_token.id ], resolver.agent_readable_config_item_ids
    assert_equal [ local_token.id ], SessionConfigResolver.resolve(session)[:config_item_ids]
  end

  test "without an MCP proxy the agent may read what a remote server references" do
    Settings.mcp.stubs(:proxy_url).returns("")
    token = create(:config_item, :secret, scope: @project, name: "REMOTE_TOKEN")
    remote = create(:mcp_server, :custom, transport: "http", url: "https://tracker.example.com/mcp", scope: @project,
                                          headers: { "Authorization" => "Bearer config_item:REMOTE_TOKEN" })
    session = create(:terminal_session, :agent_session, user: @user, project: @project, mcp_servers: [ remote ])

    assert_equal [ token.id ], SessionConfigResolver.new(session).agent_readable_config_item_ids
  end

  test "config item breakdown records which level supplied each item" do
    base = create(:config_item, scope: @project, name: "BASE_KEY")
    step_item = create(:config_item, scope: @project, name: "STEP_KEY")
    session = build_workflow_session(
      workflow_config: { "base_config_item_ids" => [ base.id ] },
      step_config_item_ids: [ step_item.id ]
    )

    breakdown = SessionConfigResolver.resolve_with_breakdown(session)[:config_items]

    assert_equal [ base.id ], breakdown[:from_workflow_base]
    assert_equal [ step_item.id ], breakdown[:from_step]
    assert_equal [ base.id, step_item.id ].sort, breakdown[:resolved].sort
  end

  # === AWS roles: workflow base + step, never inherited ===

  test "workflow session merges workflow base and step AWS roles, and inherit_all adds none" do
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    base = create(:aws_oidc_role, integration: integration)
    step_role = create(:aws_oidc_role, integration: integration)
    create(:aws_oidc_role, integration: integration)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true, "base_aws_oidc_role_ids" => [ base.id ] },
      step_aws_oidc_role_ids: [ step_role.id ]
    )

    assert_equal [ base.id, step_role.id ], SessionConfigResolver.resolve(session)[:aws_oidc_role_ids]
    breakdown = SessionConfigResolver.resolve_with_breakdown(session)[:aws_oidc_roles]
    assert_equal [ base.id ], breakdown[:from_workflow_base]
    assert_equal [ step_role.id ], breakdown[:from_step]
    assert_empty breakdown[:from_project_inherit_all]
  end

  test "a standalone session has no AWS roles" do
    create(:aws_oidc_role, integration: create(:integration, :cloud_access, company: @company, project: @project))
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    assert_empty SessionConfigResolver.resolve(session)[:aws_oidc_role_ids]
  end

  test "workflow session merges workflow base and step Google roles, and inherit_all adds none" do
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    base = create(:google_role, integration: integration)
    step_role = create(:google_role, integration: integration)
    create(:google_role, integration: integration)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true, "base_google_role_ids" => [ base.id ] },
      step_google_role_ids: [ step_role.id ]
    )

    assert_equal [ base.id, step_role.id ], SessionConfigResolver.resolve(session)[:google_role_ids]
    breakdown = SessionConfigResolver.resolve_with_breakdown(session)[:google_roles]
    assert_equal [ base.id ], breakdown[:from_workflow_base]
    assert_equal [ step_role.id ], breakdown[:from_step]
    assert_empty breakdown[:from_project_inherit_all]

    standalone = create(:terminal_session, :agent_session, user: @user, project: @project)
    assert_empty SessionConfigResolver.resolve(standalone)[:google_role_ids]
  end

  test "workflow session merges workflow base and step Azure roles, and inherit_all adds none" do
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    base = create(:azure_role, integration: integration)
    step_role = create(:azure_role, integration: integration)
    create(:azure_role, integration: integration)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true, "base_azure_role_ids" => [ base.id ] },
      step_azure_role_ids: [ step_role.id ]
    )

    assert_equal [ base.id, step_role.id ], SessionConfigResolver.resolve(session)[:azure_role_ids]
    breakdown = SessionConfigResolver.resolve_with_breakdown(session)[:azure_roles]
    assert_equal [ base.id ], breakdown[:from_workflow_base]
    assert_equal [ step_role.id ], breakdown[:from_step]
    assert_empty breakdown[:from_project_inherit_all]

    standalone = create(:terminal_session, :agent_session, user: @user, project: @project)
    assert_empty SessionConfigResolver.resolve(standalone)[:azure_role_ids]
  end

  # === Integrations: explicit, repository-derived and origin, never inherited ===

  test "workflow session merges the workflow's and the step's integrations, and inherit_all adds none" do
    base = create(:integration, :coder, :active, company: @company, project: @project)
    step_one = create(:integration, :coder, :active, company: @company, project: @project)
    create(:integration, :coder, :active, company: @company, project: @project)
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true, "base_integration_ids" => [ base.id ] },
      step_integration_ids: [ step_one.id ]
    )

    assert_equal [ base.id, step_one.id ], SessionConfigResolver.resolve(session)[:integration_ids]
    breakdown = SessionConfigResolver.resolve_with_breakdown(session)[:integrations]
    assert_equal [ base.id, step_one.id ], breakdown[:from_explicit]
    assert_empty breakdown[:from_repositories]
    assert_empty breakdown[:from_origin]
  end

  test "a session with nothing attached has no integrations, whatever the project has connected" do
    create(:integration, :coder, :active, company: @company, project: @project)
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    assert_empty SessionConfigResolver.resolve(session)[:integration_ids]
    assert_empty SessionConfigResolver.resolve(build_workflow_session)[:integration_ids]
  end

  test "a standalone session's set is what it was given, plus its repositories' integrations" do
    coder = create(:integration, :coder, :active, company: @company, project: @project)
    repository = create_project_repository
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.update!(integrations: [ coder ], repositories: [ repository ])

    assert_equal [ coder.id, repository.integration_id ], SessionConfigResolver.resolve(session)[:integration_ids]
  end

  test "the integration of an attached repository is in the set without being attached twice" do
    repository = create_project_repository
    session = build_workflow_session(step_repository_ids: [ repository.id ])

    assert_equal [ repository.integration_id ], SessionConfigResolver.resolve(session)[:integration_ids]
    assert_equal [ repository.integration_id ], SessionConfigResolver.resolve_with_breakdown(session)[:integrations][:from_repositories]
  end

  test "the install a run started from is in the set" do
    teams = Integration.create!(provider: :teams, company: @company, connected_by: @user, name: "Contoso", status: :active,
                                settings: { "tenant_id" => TEAMS_CUSTOMER_TENANT })
    session = build_workflow_session(run_shared_context: { "chat" => { "provider" => "teams", "integration_id" => teams.id } })

    assert_equal [ teams.id ], SessionConfigResolver.resolve(session)[:integration_ids]
  end

  test "an origin integration of another company is not in the set" do
    foreign = Integration.create!(provider: :teams, company: create(:company), connected_by: create(:user), name: "Other",
                                  status: :active, settings: { "tenant_id" => "00000000-0000-4000-8000-0000000000cc" })
    session = build_workflow_session(run_shared_context: { "chat" => { "provider" => "teams", "integration_id" => foreign.id } })

    assert_empty SessionConfigResolver.resolve(session)[:integration_ids]
  end

  # === Trackers: explicit and origin, never inherited (docs/design/session-trackers.md §4.3) ===

  def create_project_tracker(project = @project, **attributes)
    integration = create(:integration, :azure_devops, :active, company: project.company, project: project)
    create(:project_tracker, integration: integration, project: project, **attributes)
  end

  test "workflow session merges the workflow's and the step's trackers, and inherit_all adds none" do
    base = create_project_tracker
    step_one = create_project_tracker
    create_project_tracker
    session = build_workflow_session(
      workflow_config: { "inherit_all_project_resources" => true, "base_tracker_ids" => [ base.id ] },
      step_tracker_ids: [ step_one.id ]
    )

    assert_equal [ base.id, step_one.id ], SessionConfigResolver.resolve(session)[:tracker_ids]
    breakdown = SessionConfigResolver.resolve_with_breakdown(session)[:trackers]
    assert_equal [ base.id, step_one.id ], breakdown[:from_explicit]
    assert_empty breakdown[:from_origin]
  end

  test "a session with nothing attached has no trackers, whatever the project has connected" do
    create_project_tracker(primary: true)
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    assert_empty SessionConfigResolver.resolve(session)[:tracker_ids]
    assert_empty SessionConfigResolver.resolve(build_workflow_session)[:tracker_ids]
  end

  test "a standalone session's set is what it was given" do
    tracker = create_project_tracker
    create_project_tracker
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.update!(trackers: [ tracker ])

    assert_equal [ tracker.id ], SessionConfigResolver.resolve(session)[:tracker_ids]
  end

  test "the tracker a run started from is in the set, from the context a tracker event writes" do
    tracker = create_project_tracker(handle: "boards")
    event = TriggerEvent.new(source: TriggerBinding::TRACKER_SOURCE, event_type: "tracker.issue.created",
                             data: { "tracker" => { "id" => tracker.id, "handle" => "boards", "provider" => "azure_devops" },
                                     "issue" => { "key" => "11" } })
    context = Trackers::TriggerSupport.run_context(event)
    session = build_workflow_session(run_shared_context: context)

    assert_equal [ tracker.id ], SessionConfigResolver.resolve(session)[:tracker_ids]
    assert_equal [ tracker.id ], SessionConfigResolver.resolve_with_breakdown(session)[:trackers][:from_origin]
  end

  test "an origin tracker of another project is not in the set" do
    other_company = create(:company)
    foreign = create_project_tracker(create(:project, company: other_company, owner: create(:user, company: other_company)))
    session = build_workflow_session(run_shared_context: { "tracker" => { "project_tracker_id" => foreign.id } })

    assert_empty SessionConfigResolver.resolve(session)[:tracker_ids]
  end

  test "the origin tracker's connection is not added to the integration set" do
    tracker = create_project_tracker
    session = build_workflow_session(run_shared_context: { "tracker" => { "project_tracker_id" => tracker.id } })

    assert_empty SessionConfigResolver.resolve(session)[:integration_ids]
  end

  # === Story 29.5: Step required_agent_runtime ===

  test "step required_agent_runtime overrides everything" do
    create(:agent_credential, user: @user, agent_type: "gemini_cli")
    session = build_workflow_session(
      agent_runtime: "codex",
      step_required_agent_runtime: "claude_code"
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal "claude_code", result[:agent_runtime]
  end

  test "workflow_run agent_runtime used when step has no requirement" do
    session = build_workflow_session(
      agent_runtime: "gemini_cli",
      step_required_agent_runtime: nil
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal "gemini_cli", result[:agent_runtime]
  end

  test "step required_agent_runtime resolves a supported runtime" do
    session = build_workflow_session(
      agent_runtime: "codex",
      step_required_agent_runtime: "gemini_cli"
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal "gemini_cli", result[:agent_runtime]
  end

  test "user latest credential used when no step or run runtime" do
    create(:agent_credential, user: @user, agent_type: "codex")
    session = build_workflow_session(
      agent_runtime: nil,
      step_required_agent_runtime: nil
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal "codex", result[:agent_runtime]
  end

  test "falls back to claude_code when no credentials at all" do
    session = build_workflow_session(
      agent_runtime: nil,
      step_required_agent_runtime: nil
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal "claude_code", result[:agent_runtime]
  end

  # === Story 29.4: Input Assets Resolution with Board Task Assets ===

  test "workflow session merges base + run assets for board_triggered" do
    base, run = project_assets(2)
    session = build_board_triggered_session(
      workflow_config: { "base_asset_ids" => [ base ] },
      run_input_asset_ids: [ run ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:input_asset_ids], base
    assert_includes result[:input_asset_ids], run
    assert_equal :board_triggered, result[:session_type]
  end

  test "workflow session without board_task returns base + run assets" do
    base, run = project_assets(2)
    session = build_workflow_session(
      workflow_config: { "base_asset_ids" => [ base ] },
      run_input_asset_ids: [ run ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ base, run ], result[:input_asset_ids]
  end

  test "workflow session merges base + step + run assets" do
    base, step, run = project_assets(3)
    session = build_workflow_session(
      workflow_config: { "base_asset_ids" => [ base ] },
      step_asset_ids: [ step ],
      run_input_asset_ids: [ run ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ base, step, run ], result[:input_asset_ids]
  end

  test "workflow session deduplicates assets shared across base and step" do
    shared, own = project_assets(2)
    session = build_workflow_session(
      workflow_config: { "base_asset_ids" => [ shared ] },
      step_asset_ids: [ shared, own ]
    )

    result = SessionConfigResolver.resolve(session)

    assert_equal [ shared, own ], result[:input_asset_ids]
  end

  # === Story 29.7: Config Resolution Traceability ===

  test "resolve_with_breakdown returns agent_runtime_source step_required" do
    session = build_workflow_session(
      step_required_agent_runtime: "claude_code",
      agent_runtime: "gemini_cli"
    )

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal "step_required", result[:agent_runtime_source]
  end

  test "resolve_with_breakdown returns agent_runtime_source run_override" do
    session = build_workflow_session(agent_runtime: "codex")

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal "run_override", result[:agent_runtime_source]
  end

  test "resolve_with_breakdown returns agent_runtime_source fallback" do
    session = build_workflow_session(agent_runtime: nil)

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal "fallback", result[:agent_runtime_source]
  end

  test "resolve_with_breakdown returns tool breakdown for workflow" do
    base, *own = project_tools(3)
    session = build_workflow_session(
      workflow_config: { "base_tool_ids" => [ base ] },
      step_tool_ids: own
    )

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal [ base ], result[:tools][:from_workflow_base]
    assert_equal own, result[:tools][:from_step]
    assert_equal [ base, *own ], result[:tools][:resolved].sort
  end

  test "resolve_with_breakdown returns input_asset breakdown" do
    base, step, run = project_assets(3)
    session = build_workflow_session(
      workflow_config: { "base_asset_ids" => [ base ] },
      step_asset_ids: [ step ],
      run_input_asset_ids: [ run ]
    )

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal [ base ], result[:input_assets][:from_workflow_base]
    assert_equal [ step ], result[:input_assets][:from_step]
    assert_equal [ run ], result[:input_assets][:from_run_user]
    assert_equal [ base, step, run ], result[:input_assets][:resolved]
  end

  test "resolve_with_breakdown returns repository project fallback for board_triggered sessions" do
    repo = create_project_repository
    session = build_board_triggered_session(
      run_repository_ids: [],
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal [], result[:repositories][:from_run]
    assert_includes result[:repositories][:from_project_fallback], repo.id
    assert_includes result[:repositories][:resolved], repo.id
  end

  test "resolve_with_breakdown repository fallback includes company repositories visible to project" do
    repo = create_project_repository
    session = build_board_triggered_session(
      run_repository_ids: [],
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal [], result[:repositories][:from_run]
    assert_includes result[:repositories][:from_project_fallback], repo.id
    assert_includes result[:repositories][:resolved], repo.id
  end

  test "resolve_with_breakdown omits project repository fallback when inherit_all_project_resources false" do
    create_project_repository
    session = build_board_triggered_session(
      run_repository_ids: [],
      workflow_config: { "inherit_all_project_resources" => false }
    )

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal [], result[:repositories][:from_run]
    assert_equal [], result[:repositories][:from_project_fallback]
    assert_equal [], result[:repositories][:resolved]
  end

  test "resolve_with_breakdown omits the project fallback once a level chooses a repository" do
    chosen = create_project_repository
    create_project_repository

    session = build_board_triggered_session(
      step_repository_ids: [ chosen.id ],
      workflow_config: { "inherit_all_project_resources" => true }
    )

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal [ chosen.id ], result[:repositories][:from_step]
    assert_equal [], result[:repositories][:from_project_fallback]
    assert_equal [ chosen.id ], result[:repositories][:resolved]
  end

  test "resolve_with_breakdown returns session_direct for standalone" do
    tool = create(:tool, scope: @project)
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.tools << tool

    result = SessionConfigResolver.resolve_with_breakdown(session)

    assert_equal "session_direct", result[:agent_runtime_source]
    assert_includes result[:tools][:from_session_direct], tool.id
  end

  test "context_result includes config_resolution in to_json_hash" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project,
      mode: "non_interactive", initial_prompt: "work")

    result = SessionContextConstructor.build_result(session)
    json = result.to_json_hash

    assert json.key?(:config_resolution)
    assert_equal "standalone", json[:config_resolution][:session_type].to_s
  end

  test "standalone session input_assets are pass-through" do
    asset = create(:asset, scope: @project, created_by: @user)
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.input_assets << asset

    result = SessionConfigResolver.resolve(session)

    assert_includes result[:input_asset_ids], asset.id
  end

  # --- BMAD Enabled Resolution ---

  test "resolve_bmad_enabled returns true for standalone session with bmad_enabled" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project,
                     session_config: { "bmad_enabled" => true })

    result = SessionConfigResolver.resolve(session)

    assert result[:bmad_enabled]
  end

  test "resolve_bmad_enabled returns false for standalone session without bmad_enabled" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)

    result = SessionConfigResolver.resolve(session)

    refute result[:bmad_enabled]
  end

  test "resolve_bmad_enabled returns true for workflow step with bmad_enabled" do
    session = build_workflow_session(step_bmad_enabled: true)

    result = SessionConfigResolver.resolve(session)

    assert result[:bmad_enabled]
  end

  test "resolve_bmad_enabled returns false for workflow step without bmad_enabled" do
    session = build_workflow_session

    result = SessionConfigResolver.resolve(session)

    refute result[:bmad_enabled]
  end

  test "resolve_bmad_enabled included in resolve_with_breakdown" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project,
                     session_config: { "bmad_enabled" => true })

    breakdown = SessionConfigResolver.resolve_with_breakdown(session)

    assert breakdown[:bmad_enabled]
  end

  # --- Pages (docs/design/interactive-pages.md §6.5) ---

  test "a step's session reads the pages listed for it, and edits those given to edit and those its run or task made" do
    session = build_board_triggered_session
    step_run = session.step_run
    run = step_run.workflow_run
    base_read, step_read, base_edit, step_edit, both = create_list(:page, 5, project: @project)
    made_by_run = create(:page, project: @project, workflow_run: run)
    made_on_task = create(:page, project: @project, board_task: run.board_task)
    create(:page, project: create(:project, :standalone), workflow_run: run)
    create(:page, project: @project)
    WorkflowResourceLink.replace_pages!(run.workflow, read: [ base_read.id, both.id ], edit: [ base_edit.id ])
    StepResourceLink.replace_pages!(step_run.step, read: [ step_read.id ], edit: [ step_edit.id, both.id ])

    inputs = SessionConfigResolver.resolve(session.reload)[:page_inputs]

    assert_equal({ base_read.id => "read", step_read.id => "read", base_edit.id => "edit", step_edit.id => "edit",
                   both.id => "edit", made_by_run.id => "edit", made_on_task.id => "edit" }, inputs)
  end

  test "a standalone session's page inputs are the pages it was given" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    page = create(:page, project: @project)
    Pages::Inputs.attach!(session, { page.id => "edit" })

    assert_equal({ page.id => "edit" }, SessionConfigResolver.resolve(session.reload)[:page_inputs])
  end

  # --- Tool limits (docs/design/mcp-step-tool-allowlist.md §4.1) ---

  test "a step session starts with the tools every route's limit allows" do
    tracker = create(:mcp_server, :custom, scope: @project, transport: :http, url: "https://tracker.example.com/mcp")
    docs = create(:mcp_server, :custom, scope: @project, transport: :http, url: "https://docs.example.com/mcp")
    session = build_workflow_session(step_mcp_server_ids: [ tracker.id, docs.id ],
                                     workflow_config: { "base_mcp_server_ids" => [ tracker.id ] })
    session.step_run.step.update!(mcp_tool_limits: { tracker.id => %w[search_issues update_issue] })
    session.step_run.workflow_run.workflow.update!(config: { "base_mcp_server_ids" => [ tracker.id ],
                                                             "base_mcp_tool_limits" => { tracker.id => %w[search_issues get_issue] } })

    limits = SessionConfigResolver.resolve(session.reload)[:mcp_tool_limits]

    assert_equal({ tracker.id.to_s => %w[search_issues] }, limits)
  end

  test "a server every project resource brings has no limit unless a route to it carries one" do
    tracker = create(:mcp_server, :custom, scope: @project, transport: :http, url: "https://tracker.example.com/mcp")
    session = build_workflow_session(workflow_config: { "inherit_all_project_resources" => true })

    resolved = SessionConfigResolver.resolve(session)

    assert_includes resolved[:mcp_server_ids], tracker.id
    assert_equal({}, resolved[:mcp_tool_limits])
  end

  test "an interactive session keeps the limits it was set up with" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project, mcp_tool_limits: { 9 => %w[a] })

    assert_equal({ "9" => %w[a] }, SessionConfigResolver.resolve(session)[:mcp_tool_limits])
  end

  private

  def project_assets(count)
    Array.new(count) { create(:asset, scope: @project).id }
  end

  def project_tools(count)
    Array.new(count) { create(:tool, scope: @project).id }
  end

  def build_workflow_session(step_tool_ids: [], step_skill_ids: [], step_mcp_server_ids: [],
                             step_asset_ids: [],
                             agent_runtime: "claude_code", step_agent: nil,
                             run_mode: "interactive", step_repository_ids: [],
                             run_repository_ids: [], run_input_asset_ids: [],
                             board_task: nil, workflow_config: {},
                             step_required_agent_runtime: nil,
                             step_config_item_ids: [],
                             step_aws_oidc_role_ids: [],
                             step_google_role_ids: [],
                             step_azure_role_ids: [],
                             step_integration_ids: [],
                             step_tracker_ids: [],
                             run_shared_context: {},
                             step_bmad_enabled: false)
    # Scoped to @project, the same project the run and the session belong to —
    # config item attachments are validated against the workflow's own project,
    # so a workflow in some other project could not name them.
    # The resolver merges whatever ids are linked; ownership is the models' job, so
    # the links are planted past validation.
    workflow = create(:workflow, scope: @project)
    workflow.update_column(:config, workflow_config)
    ResourceLink::COLUMNS.each do |list, column|
      WorkflowResourceLink.replace!(workflow, column, workflow_config["base_#{list}"])
    end
    step = create(:step, workflow: workflow, agent: step_agent, config_item_ids: step_config_item_ids,
      required_agent_runtime: step_required_agent_runtime, bmad_enabled: step_bmad_enabled)
    { tool_id: step_tool_ids, skill_id: step_skill_ids, mcp_server_id: step_mcp_server_ids,
      asset_id: step_asset_ids, repository_id: step_repository_ids,
      aws_oidc_role_id: step_aws_oidc_role_ids, google_role_id: step_google_role_ids,
      azure_role_id: step_azure_role_ids,
      integration_id: step_integration_ids,
      project_tracker_id: step_tracker_ids }.each do |column, ids|
      StepResourceLink.replace!(step, column, ids)
    end
    workflow_run = create(:workflow_run, workflow: workflow, project: @project, user: @user,
      agent_runtime: agent_runtime, mode: run_mode, repository_ids: run_repository_ids,
      input_asset_ids: run_input_asset_ids, board_task: board_task, shared_context: run_shared_context)

    session = create(:terminal_session, user: @user, project: @project,
      session_type: "workflow_step", agent_type: agent_runtime || "claude_code")

    create(:step_run, workflow_run: workflow_run, step: step, terminal_session: session)
    session.reload

    session
  end

  def create_project_repository
    integration = create(:integration, :github, company: @company, connected_by: @user)
    create(:repository, scope: @project, integration: integration)
  end

  def build_board_triggered_session(**opts)
    board = create(:board, project: @project)
    column = create(:board_column, board: board)
    task = create(:board_task, board: board, board_column: column)

    build_workflow_session(**opts.merge(board_task: task))
  end
end
