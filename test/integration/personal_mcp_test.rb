# frozen_string_literal: true

require "test_helper"

# The personal (session-less) MCP server: one amcp_ token per user on the
# same /mcp endpoint, serving audience-:user registry tools with the user's
# own access level.
class PersonalMCPTest < ActionDispatch::IntegrationTest
  setup do
    @user = create(:user, :with_company)
    @company = @user.companies.first
    @project = create(:project, company: @company, owner: @user)
    @token = @user.regenerate_mcp_token!
  end

  def rpc(method, params = {}, token: @token, protocol_version: nil)
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: method, params: params }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{token}",
                    "MCP-Protocol-Version" => protocol_version }.compact
    response.parsed_body
  end

  def initialize_with(version)
    rpc("initialize", { protocolVersion: version, capabilities: {},
                        clientInfo: { name: "test-client", version: "1" } }).dig("result", "protocolVersion")
  end

  # One request of the stateless "modern" lifecycle (2026-07-28, SEP-2575) —
  # the one Claude Code speaks: no `initialize`, no session id, the protocol
  # version and client capabilities carried in a per-request `_meta` envelope
  # and mirrored in routing headers.
  def modern_rpc(method, params = {}, name: nil, version: MCP::Configuration::LATEST_MODERN_PROTOCOL_VERSION)
    envelope = {
      "io.modelcontextprotocol/protocolVersion" => version,
      "io.modelcontextprotocol/clientCapabilities" => {},
      "io.modelcontextprotocol/clientInfo" => { name: "claude-code", version: "1" }
    }
    post "/mcp",
         params: { jsonrpc: "2.0", id: 1, method: method, params: params.merge(_meta: envelope) }.to_json,
         headers: { "Content-Type" => "application/json",
                    "Accept" => "application/json, text/event-stream",
                    "Authorization" => "Bearer #{@token}",
                    "MCP-Protocol-Version" => version,
                    "Mcp-Method" => method,
                    "Mcp-Name" => name }.compact
    response.parsed_body
  end

  def prompt_text(name)
    rpc("prompts/get", { name: name, arguments: {} }).dig("result", "messages").first.dig("content", "text")
  end

  SKILL_URIS = %w[skill://setup-project/SKILL.md skill://build-workflow/SKILL.md
                  skill://author-step/SKILL.md skill://publish-template/SKILL.md].freeze

  def read_resource(uri)
    rpc("resources/read", { uri: uri }).dig("result", "contents").sole
  end

  def frontmatter(text)
    YAML.safe_load(text[/\A---\n(.*?)\n---\n/m, 1])
  end

  test "token lifecycle: regenerate rotates, disable revokes" do
    old_token = @token
    new_token = @user.regenerate_mcp_token!

    rpc("tools/list", token: old_token)
    assert_response :unauthorized

    rpc("tools/list", token: new_token)
    assert_response :success

    @user.disable_mcp_token!
    rpc("tools/list", token: new_token)
    assert_response :unauthorized
  end

  test "tools/list serves the user-audience registry tools" do
    names = rpc("tools/list").dig("result", "tools").map { |t| t["name"] }

    assert_includes names, "list_companies"
    assert_includes names, "list_projects"
    # Session-audience tools never leak into the personal server.
    refute_includes names, "board_list_tasks"
    refute_includes names, "meta_create_tool"
  end

  # The server name prefixes every tool inside the client
  # (`mcp__flow__list_projects`), so it is user-visible surface — renaming it is
  # a wire change, not a cosmetic one.
  # A server built for one request cannot hold a `subscriptions/listen` stream open.
  # Copilot CLI's client dropped the whole server on the stream that ended at once.
  test "a modern client is offered no notification stream and asking for one is refused" do
    capabilities = modern_rpc("server/discover").dig("result", "capabilities")
    assert capabilities.present?
    assert capabilities.values.none? { |capability| capability.is_a?(Hash) && capability["listChanged"] }

    body = modern_rpc("subscriptions/listen", { notifications: { toolsListChanged: true } })
    assert_equal(-32_601, body.dig("error", "code"))
    refute_equal "text/event-stream", response.media_type
  end

  test "the server introduces itself as flow" do
    info = rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {},
                               clientInfo: { name: "test-client", version: "1" } })
           .dig("result", "serverInfo")

    assert_equal "flow", info["name"]
  end

  test "a narrowed tool selection is what the server serves, catalog included" do
    @user.update!(mcp_enabled_tools: %w[list_projects])

    names = rpc("tools/list").dig("result", "tools").map { |t| t["name"] }
    assert_equal %w[list_projects], names

    # A catalog advertising tools the client cannot call is worse than no
    # catalog: the agent plans a call that comes back "unknown tool".
    catalog = prompt_text("tool_catalog")
    assert_match(/`list_projects`/, catalog)
    refute_match(/`list_companies`/, catalog)
  end

  test "personal tools are not materialized as shadow rows and stay out of session serving" do
    Tools::Reconciler.run!

    assert_not Tool.exists?(name: "list_companies")
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    assert_empty session.available_tools.map(&:name) & %w[list_companies list_projects]
  end

  test "list_companies and list_projects answer with the user's own scope" do
    other = create(:user, :with_company)
    create(:project, company: other.companies.first, owner: other)

    body = rpc("tools/call", { name: "list_companies", arguments: {} })
    companies = JSON.parse(body.dig("result", "content").first["text"])["companies"]
    assert_equal [ @company.id ], companies.map { |c| c["id"] }

    body = rpc("tools/call", { name: "list_projects", arguments: {} })
    projects = JSON.parse(body.dig("result", "content").first["text"])["projects"]
    assert_equal [ [ @project.id, @company.id ] ], projects.map { |p| p.values_at("id", "company_id") }
  end

  # An employee who is not the owner and not a company admin used to pay
  # Project#accessible_by? per row: one membership lookup and one collaborator
  # exists? for every project in the company (Sentry N+1 on MCPController#handle).
  test "list_projects does not re-check access per project" do
    colleague = create(:user, :employee, company: @company)
    create_list(:project, 8, company: @company, owner: colleague)
    shared = create(:project, company: @company, owner: colleague)
    shared.add_collaborator(@user)

    per_row = 0
    counter = lambda do |_name, _start, _finish, _id, payload|
      sql = payload[:sql].to_s
      per_row += 1 if sql.include?('SELECT 1 AS one FROM "project_collaborators"')
      per_row += 1 if sql.include?('SELECT "company_memberships".* FROM "company_memberships"')
    end

    body = nil
    ActiveSupport::Notifications.subscribed(counter, "sql.active_record") do
      body = rpc("tools/call", { name: "list_projects", arguments: {} })
    end

    projects = JSON.parse(body.dig("result", "content").first["text"])["projects"]
    assert_equal [ @project.id, shared.id ].sort, projects.map { |p| p["id"] }.sort
    assert_equal 0, per_row
  end

  test "list_projects includes every project in a company the caller administers" do
    admin = create(:user, :admin, company: @company)
    other = create(:project, company: @company, owner: @user)

    body = rpc("tools/call", { name: "list_projects", arguments: {} }, token: admin.regenerate_mcp_token!)
    projects = JSON.parse(body.dig("result", "content").first["text"])["projects"]
    assert_equal [ @project.id, other.id ].sort, projects.map { |p| p["id"] }.sort
  end

  # Project.for_user spans every membership; the token reaches only the companies
  # whose sign-in policy it was issued under.
  test "list_projects leaves out a company the token was not issued for" do
    sso_only = create(:company)
    create(:company_membership, :admin, user: @user, company: sso_only)
    create(:project, company: sso_only, owner: @user)
    connection = create(:identity_provider, company: sso_only, kind: "oidc")
    CompanyAuthPolicy.where(company: sso_only).update_all(enabled: false)
    create(:company_auth_policy, company: sso_only, identity_provider: connection, enabled: true)

    body = rpc("tools/call", { name: "list_projects", arguments: {} })
    projects = JSON.parse(body.dig("result", "content").first["text"])["projects"]
    assert_equal [ @project.id ], projects.map { |p| p["id"] }
  end

  test "the tool catalog prompt lists every tool the server serves" do
    catalog = prompt_text("tool_catalog")
    served = rpc("tools/list").dig("result", "tools").map { |t| t["name"] }
    missing = served.reject { |name| catalog.include?("`#{name}`") }
    assert_empty missing, "tool catalog prompt is missing: #{missing.join(', ')}"
  end

  # The guides used to be prompts too; the model can only reach them as skills.
  test "no guide is served as a prompt any more" do
    names = rpc("prompts/list").dig("result", "prompts").map { |p| p["name"] }

    assert_empty names & %w[setup_project build_workflow author_step publish_template]
    assert_equal(-32602, rpc("prompts/get", { name: "setup_project", arguments: {} }).dig("error", "code"))
  end

  test "the guides cover the flows they are named for" do
    wf = read_resource("skill://build-workflow/SKILL.md")["text"]
    assert_match(/create_workflow/, wf)
    assert_match(/trigger_workflow/, wf)

    step = read_resource("skill://author-step/SKILL.md")["text"]
    assert_match(/instructions/i, step)
    assert_match(/depends_on_step_ids/, step)

    setup = read_resource("skill://setup-project/SKILL.md")["text"]
    assert_match(/create_project/, setup)
    # The from-scratch path only works because the board can be created here.
    assert_match(/setup_board/, setup)
    assert_match(/get_integration_setup_url/, setup)
  end

  test "the server introduces itself with instructions when a client connects" do
    instructions = rpc("initialize", { protocolVersion: "2025-06-18", capabilities: {},
                                       clientInfo: { name: "test-client", version: "1" } }).dig("result", "instructions")

    assert_match(/project_id/, instructions)
    assert_match(/list_companies/, instructions)
    # Claude Code cuts instructions at 4,096 characters, and Codex asks that
    # the first 512 make sense on their own.
    assert_operator instructions.length, :<=, 4096
    assert_operator instructions.split("\n\n").first.length, :<=, 512

    # The model can read a resource but has no way to run a prompt.
    prompts = rpc("prompts/list").dig("result", "prompts").map { |p| p["name"] }
    named = prompts.select { |name| instructions.include?(name) }
    assert_empty named, "instructions send the model to prompts it cannot run: #{named.join(', ')}"

    served = rpc("resources/list").dig("result", "resources").map { |r| r["uri"] }
    pointed = instructions.scan(%r{skill://[^\s`]+})
    assert_equal SKILL_URIS.sort, pointed.sort
    assert_empty pointed - served
  end

  test "the guides are served as skill resources" do
    listed = rpc("resources/list").dig("result", "resources").index_by { |r| r["uri"] }

    SKILL_URIS.each do |uri|
      directory = uri[%r{\Askill://([^/]+)/SKILL\.md\z}, 1]
      assert_equal "text/markdown", listed.dig(uri, "mimeType")
      assert_equal directory, listed.dig(uri, "name")

      contents = read_resource(uri)
      assert_equal "text/markdown", contents["mimeType"]
      assert_equal directory, frontmatter(contents["text"])["name"]
      assert_equal listed.dig(uri, "description"), frontmatter(contents["text"])["description"]
    end
  end

  # A host checks every file it loads against the manifest (SEP-2640), so a
  # digest taken from anything but the bytes `resources/read` serves makes
  # the skill unloadable.
  test "skills/list describes exactly the bytes resources/read serves" do
    skills = rpc("skills/list").dig("result", "skills")
    assert_equal SKILL_URIS.sort, skills.map { |s| s["uri"] }.sort

    skills.each do |skill|
      text = read_resource(skill["uri"])["text"]
      file = skill["resources"].sole

      assert_equal skill["uri"], file["uri"]
      assert_equal "sha256:#{Digest::SHA256.hexdigest(text)}", file["digest"]
      assert_equal text.bytesize, file["size"]
      assert_equal frontmatter(text), skill["frontmatter"]
    end
  end

  test "skills/get answers for every served skill and refuses an unknown one" do
    listed = rpc("skills/list").dig("result", "skills").index_by { |s| s["uri"] }

    SKILL_URIS.each do |uri|
      assert_equal listed[uri], rpc("skills/get", { uri: uri }).dig("result", "skill")
    end

    %w[skill://unknown/SKILL.md aixle://reference/system].each do |uri|
      assert_equal(-32602, rpc("skills/get", { uri: uri }).dig("error", "code"), uri)
    end
  end

  test "the skills extension is declared to a modern client" do
    capabilities = modern_rpc("server/discover").dig("result", "capabilities")

    assert_equal({}, capabilities.dig("extensions", "io.modelcontextprotocol/skills"))
    assert_includes capabilities.keys, "resources"
  end

  # ── the legacy `initialize` handshake ──

  test "a modern offer is counter-offered the newest handshake version" do
    # The modern lifecycle has no handshake, so `initialize` must never agree
    # to 2026-07-28 — the version Claude Code always offers. Echoing it back
    # promised result shapes the handshake era does not emit, and the client
    # discarded every list response and registered no tools at all.
    assert_equal MCP::Configuration::LATEST_HANDSHAKE_PROTOCOL_VERSION, initialize_with("2026-07-28")
  end

  test "an offer the handshake serves is agreed to unchanged" do
    MCP::Configuration::SUPPORTED_HANDSHAKE_PROTOCOL_VERSIONS.each do |version|
      assert_equal version, initialize_with(version)
    end
  end

  test "an unrecognized offer is counter-offered the newest handshake version" do
    assert_equal MCP::Configuration::LATEST_HANDSHAKE_PROTOCOL_VERSION, initialize_with("not-a-version")
  end

  test "an offer that is not a string still gets the spec's invalid-params error" do
    error = rpc("initialize", { protocolVersion: 20260728, capabilities: {},
                                clientInfo: { name: "test-client", version: "1" } })["error"]

    assert_equal(-32602, error["code"])
  end

  test "the handshake list responses match the negotiated version" do
    negotiated = initialize_with("2026-07-28")

    # The client sends the negotiated version back on every subsequent request:
    # it has to be accepted, and the results have to be valid for it — which
    # on a handshake version means neither `resultType` nor the cache hints,
    # fields a pre-2026 client does not know.
    { "tools/list" => "tools", "prompts/list" => "prompts", "resources/list" => "resources" }
      .each do |method, key|
      result = rpc(method, {}, protocol_version: negotiated)["result"]

      assert_response :success
      assert_not_empty result[key]
      assert_nil result["resultType"]
      assert_nil result["ttlMs"]
      assert_nil result["cacheScope"]
    end
  end

  # ── the modern (SEP-2575) lifecycle ──

  test "the modern list responses carry the resultType and cache hints their schema requires" do
    # The actual Claude Code failure: it never negotiates through
    # `initialize`, it sends the per-request envelope, and 2026-07-28 makes
    # `resultType` (SEP-2322) required on every result and `ttlMs`/`cacheScope`
    # (SEP-2549) required on the cacheable ones. Unstamped, every list response
    # failed the client's schema check and the server exposed 0 tools.
    { "tools/list" => "tools", "prompts/list" => "prompts", "resources/list" => "resources",
      "skills/list" => "skills" }
      .each do |method, key|
      result = modern_rpc(method)["result"]

      assert_response :success
      assert_not_empty result[key], "#{method} served nothing"
      assert_equal "complete", result["resultType"], "#{method} is missing resultType"
      assert_equal 0, result["ttlMs"], "#{method} is missing the ttlMs cache hint"
      assert_equal "private", result["cacheScope"], "#{method} is missing the cacheScope cache hint"
    end
  end

  test "a modern tools/call is dispatched and its result is stamped" do
    result = modern_rpc("tools/call", { name: "list_companies", arguments: {} },
                        name: "list_companies")["result"]

    assert_response :success
    assert_equal "complete", result["resultType"]
    companies = JSON.parse(result["content"].first["text"])["companies"]
    assert_equal [ @company.id ], companies.map { |c| c["id"] }
    assert_equal({ "companies" => companies }, result["structuredContent"])
  end

  # Claude Code reads a present `"structuredContent": null` in place of the content.
  test "a modern tools/call that fails sends no structuredContent" do
    result = modern_rpc("tools/call", { name: "list_board_columns", arguments: { project_id: @project.id } },
                        name: "list_board_columns")["result"]

    assert result["isError"]
    assert_not result.key?("structuredContent")
  end

  test "a modern request for a version the server does not serve is refused with -32022" do
    error = modern_rpc("tools/list", version: "2099-01-01")["error"]

    assert_equal(-32022, error["code"])
    assert_equal MCP::Configuration::SUPPORTED_MODERN_PROTOCOL_VERSIONS, error.dig("data", "supported")
  end

  test "the platform reference is served as a resource" do
    listed = rpc("resources/list").dig("result", "resources")
    assert_equal SKILL_URIS + [ "aixle://reference/system" ], listed.map { |r| r["uri"] }

    contents = rpc("resources/read", { uri: "aixle://reference/system" }).dig("result", "contents").first
    assert_equal "text/markdown", contents["mimeType"]
    assert_match(/Aixle Platform/, contents["text"])
  end

  test "the last-used timestamp is touched on requests" do
    assert_nil @user.mcp_token_last_used_at

    rpc("tools/list")

    assert_not_nil @user.reload.mcp_token_last_used_at
  end

  test "the last-used timestamp is written at most every few minutes, not on every call" do
    rpc("tools/list")
    first = @user.reload.mcp_token_last_used_at

    travel 1.minute do
      rpc("tools/list")
      assert_equal first, @user.reload.mcp_token_last_used_at
    end

    travel User::MCP_TOKEN_USE_GRANULARITY + 1.minute do
      rpc("tools/list")
      assert_operator @user.reload.mcp_token_last_used_at, :>, first
    end
  end
end
