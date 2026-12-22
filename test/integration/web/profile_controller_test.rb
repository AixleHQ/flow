# frozen_string_literal: true

require "test_helper"

class Web::ProfileControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(@user)
  end

  test "show renders profile page" do
    get profile_path
    assert_inertia_page "Profile/Show"
  end

  test "the profile lists the user's teams, and asking to stay out of teams takes them out" do
    project = create(:project, company: @company, owner: @user, name: "Ops")
    team = create(:project_team, project: project, name: "Planner")
    create(:project_team_member, project_team: team, user: @user)

    get profile_path
    assert_equal [ { "id" => team.id, "name" => "Planner", "projectId" => project.id, "projectName" => "Ops" } ],
                 inertia.props[:projectTeams]

    patch profile_path, params: { profile: { exclude_from_teams: "1" } }

    assert @user.reload.exclude_from_teams?
    assert_empty team.reload.members
  end

  test "the profile loads the handovers of every company the user owns projects in with one projects query" do
    other_companies = create_list(:company, 2)
    other_companies.each { |company| create(:company_membership, :admin, user: @user, company: company) }
    expected = [ @company, *other_companies ].to_h do |company|
      [ @user.company_memberships.find_by!(company: company).id, [ create(:project, company: company, owner: @user).id ] ]
    end

    assert_queries_match(/FROM "projects" WHERE "projects"\."company_id" IN/, count: 1) { get profile_path }

    actual = inertia.props[:projectHandovers].to_h { |handover| [ handover[:membershipId], handover[:projects].pluck(:id) ] }
    assert_equal expected, actual
  end

  test "update redirects on success" do
    patch profile_path, params: { profile: { name: "Updated Name" } }
    assert_response :redirect
  end

  # Regression: the profile form edits the name (User) AND the agent language,
  # which is a per-company onboarding answer on the MEMBERSHIP. Permitting only
  # :name in profile_params made language changes silently no-op.
  test "update saves the agent language onto the CURRENT membership" do
    patch profile_path, params: { profile: { name: "Updated Name", preferred_agent_language: "ru" } }

    assert_response :redirect
    assert_equal "Updated Name", @user.reload.name
    assert_equal "ru", @user.company_memberships.find_by!(company: @company).preferred_agent_language
  end

  # Session sharing is global, not per-membership: it says what this person is
  # willing to let colleagues watch, which does not change with the company they
  # happen to be acting for.
  test "update saves the session visibility preferences onto the user" do
    patch profile_path, params: { profile: { name: @user.name,
                                             share_active_sessions: "1",
                                             share_completed_sessions: "0" } }

    assert_response :redirect
    @user.reload
    assert @user.share_active_sessions
    assert_equal false, @user.share_completed_sessions # rubocop:disable Minitest/RefuteFalse
  end

  test "a session opens as the person chose on their profile, else as their position suggests" do
    get profile_path
    assert_equal "terminal", inertia.props[:profile][:sessionView]

    @user.company_memberships.find_by!(company: @company).update!(position: "marketing")
    get profile_path
    assert_equal "chat", inertia.props[:profile][:sessionView]

    patch profile_path, params: { profile: { session_view: "terminal" } }
    assert_equal "terminal", @user.reload.session_view
    get profile_path
    assert_equal "terminal", inertia.props[:profile][:sessionView]
  end

  test "update refuses a session view that is neither chat nor terminal" do
    patch profile_path, params: { profile: { session_view: "editor" } }

    assert_nil @user.reload.session_view
  end

  test "update leaves the OTHER company's language alone" do
    other = create(:company)
    other_membership = create(:company_membership, user: @user, company: other,
                                                   preferred_agent_language: "en")

    patch profile_path, params: { profile: { preferred_agent_language: "ru" } }

    assert_equal "ru", @user.company_memberships.find_by!(company: @company).preferred_agent_language
    assert_equal "en", other_membership.reload.preferred_agent_language
  end

  test "update saves the runtime order, keeping a disconnected runtime's place behind the connected ones" do
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
    create(:agent_credential, user: @user, company: @company, agent_type: "cursor_cli")
    membership = @user.company_memberships.find_by!(company: @company)
    membership.update!(runtime_order: %w[claude_code kiro_cli cursor_cli])

    patch profile_path, params: { profile: { runtime_order: %w[cursor_cli claude_code] } }

    assert_response :redirect
    assert_equal %w[cursor_cli claude_code kiro_cli], membership.reload.runtime_order
    assert_nil flash[:notice], "the card says the order was saved; a toast on every drop is noise"
  end

  test "update refuses an order that names an unknown runtime" do
    patch profile_path, params: { profile: { runtime_order: %w[claude_code made_up] } }

    assert_empty @user.company_memberships.find_by!(company: @company).runtime_order
  end

  # The usage panel reads Anthropic over HTTP. Deferring it is the contract that
  # keeps a slow or throttled vendor off the profile page's critical path.
  test "show defers the usage limits prop rather than blocking the render on the vendor" do
    get profile_path

    assert_inertia_deferred_props :usage_limits, group: "limits"
    assert_inertia_props do |props|
      !props.key?(:usageLimits)
    end
  end

  test "the deferred usage limits prop resolves to an empty list when no credential bills against a plan" do
    # Billed to the member's own AWS account, so there is no plan window to read
    # — and no request to Anthropic to find that out.
    create(:agent_credential, user: @user, company: @company, agent_type: "claude_code",
                              config_data: { "awsBedrock" => { "region" => "us-east-1" } })

    get profile_path
    inertia_load_deferred_props("limits")

    assert_inertia_props usageLimits: []
  end

  test "update_default_model redirects on success" do
    credential = create(:agent_credential, user: @user)

    put update_default_model_profile_path, params: {
      agent_credential_id: credential.id,
      default_model: "claude-sonnet-4-20250514"
    }

    assert_response :redirect
  end

  test "destroy_credential redirects on success" do
    credential = create(:agent_credential, user: @user)

    delete destroy_credential_profile_path, params: {
      agent_credential_id: credential.id
    }

    assert_response :redirect
  end

  test "destroy_credential names the runtime as its card does" do
    credential = create(:agent_credential, user: @user, company: @company, agent_type: "codex")

    delete destroy_credential_profile_path, params: { agent_credential_id: credential.id }

    assert_equal "OpenAI Codex disconnected", flash[:notice]
  end

  # The page only renders the CURRENT company's credentials, and these two actions take
  # an id — so an id from another company must not resolve. Editing or deleting it here
  # would reach across a tenant boundary into a separately-billed agent account.
  test "update_default_model refuses a credential from another company" do
    credential = other_company_credential

    put update_default_model_profile_path, params: {
      agent_credential_id: credential.id,
      default_model: "claude-sonnet-4-20250514"
    }

    assert_response :not_found
    assert_nil credential.reload.metadata["default_model"]
  end

  test "destroy_credential refuses a credential from another company" do
    credential = other_company_credential

    delete destroy_credential_profile_path, params: { agent_credential_id: credential.id }

    assert_response :not_found
    assert AgentCredential.exists?(credential.id)
  end

  # ── the MCP tab ──

  test "mcp renders its own page with the connection details and the tool catalog" do
    get mcp_profile_path

    assert_inertia_page "Profile/Mcp"
    assert_inertia_props do |props|
      assert_equal "flow", props[:mcp][:serverName]
      assert_equal Tools::PersonalMCP.public_url, props[:mcp][:serverUrl]
      # No selection yet: the client renders "everything", including tools
      # added after this page was last opened.
      assert_nil props[:mcp][:enabledTools]
      assert_includes props[:mcp][:toolGroups].flat_map { |g| g[:tools] }.map { |t| t[:name] }, "list_projects"
    end
  end

  # The token exists exactly once, in the response to the regeneration itself —
  # so the redirect has to land on the page that renders it.
  test "regenerate_mcp_token redirects to the mcp tab and shows the token once" do
    post regenerate_mcp_token_profile_path

    assert_redirected_to mcp_profile_path
    follow_redirect!
    assert_inertia_props { |props| assert props[:mcp][:token].starts_with?(User::MCP_TOKEN_PREFIX) }
    # The page holding the token is sealed in the browser's history (Inertia encrypt_history).
    assert_includes response.body, '"encryptHistory":true'

    get mcp_profile_path
    assert_inertia_props { |props| assert_nil props[:mcp][:token] }
  end

  test "disable_mcp_token redirects to the mcp tab" do
    @user.regenerate_mcp_token!

    delete disable_mcp_token_profile_path

    assert_redirected_to mcp_profile_path
    assert_not @user.reload.mcp_enabled?
  end

  test "an operator impersonating someone can neither regenerate nor disable their MCP token" do
    token = @user.regenerate_mcp_token!(proof_provider_ids: [ IdentityProvider.password.id ])
    operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(operator)
    post impersonate_admin_user_path(@user)

    post regenerate_mcp_token_profile_path

    assert_redirected_to mcp_profile_path
    assert_match(/while impersonating/, flash[:alert])
    follow_redirect!
    assert_inertia_props { |props| assert_nil props[:mcp][:token] }

    delete disable_mcp_token_profile_path

    assert_redirected_to mcp_profile_path
    assert_match(/while impersonating/, flash[:alert])
    assert_equal @user, User.find_by_mcp_token(token)
    assert_equal [ IdentityProvider.password.id ], @user.reload.mcp_token_proof_provider_ids
  end

  test "update_mcp_tools stores the selection and drops names the registry does not know" do
    patch update_mcp_tools_profile_path, params: { toolNames: %w[list_projects not_a_tool] }, as: :json

    assert_redirected_to mcp_profile_path
    assert_equal %w[list_projects], @user.reload.mcp_enabled_tools
  end

  test "update_mcp_tools stores a full selection as 'everything'" do
    @user.update!(mcp_enabled_tools: %w[list_projects])

    patch update_mcp_tools_profile_path,
          params: { toolNames: Tools::Registry.for_audience(:user).map(&:name) }, as: :json

    assert_nil @user.reload.mcp_enabled_tools
  end

  test "update_mcp_tools accepts an empty selection" do
    patch update_mcp_tools_profile_path, params: { toolNames: [] }, as: :json

    assert_empty @user.reload.mcp_enabled_tools
  end

  private

  # The same person's credential in a second company they belong to: theirs, but not
  # this page's to touch.
  def other_company_credential
    other = create(:company)
    create(:company_membership, user: @user, company: other)
    create(:agent_credential, user: @user, company: other, agent_type: "codex", metadata: {})
  end
end
