# frozen_string_literal: true

require "test_helper"

class TerminalSessionTest < ActiveSupport::TestCase
  # --- preferred_error_message (a diagnosed reason outranks the generic one) ---

  test "preferred_error_message keeps a diagnosed reason when the generic one arrives after it" do
    assert_equal "You've hit your individual spend limit",
                 TerminalSession.preferred_error_message("You've hit your individual spend limit", "Workflow cancelled")
  end

  test "preferred_error_message takes the generic reason when nothing more specific is known" do
    assert_equal "Workflow cancelled", TerminalSession.preferred_error_message(nil, "Workflow cancelled")
    assert_equal "Workflow cancelled", TerminalSession.preferred_error_message("", "Workflow cancelled")
  end

  test "preferred_error_message lets one specific reason replace another" do
    assert_equal "Agent container vanished",
                 TerminalSession.preferred_error_message("Some earlier failure", "Agent container vanished")
  end

  test "preferred_error_message keeps a diagnosed reason when the reconciler's workflow-ended text arrives" do
    assert_equal "Runner environment lost contact for 15 minutes.",
                 TerminalSession.preferred_error_message("Runner environment lost contact for 15 minutes.",
                                                         TerminalSession::WORKFLOW_ENDED_ERROR)
  end

  test "preferred_error_message keeps what it has when nothing new arrives" do
    assert_equal "Agent container vanished", TerminalSession.preferred_error_message("Agent container vanished", nil)
  end
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company)
    @project = create(:project, company: @company, owner: @user)
  end

  test "full telemetry is a session's only when its project is exported to a configured Insights" do
    exported = create(:terminal_session, user: @user, project: @project)
    other = create(:terminal_session, user: @user, project: create(:project, company: @company, owner: @user))
    connect_to_insights!(@project)

    assert exported.full_telemetry?
    assert_not other.full_telemetry?
    Settings.stubs(:insights).returns(OpenStruct.new(url: "", deployment_id: "", deployment_secret: ""))
    assert_not TerminalSession.find(exported.id).full_telemetry?
  end

  # == session_config JSONB (config_files only) ==

  test "valid with empty session_config" do
    session = build(:terminal_session, user: @user, session_config: {})
    assert session.valid?
  end

  test "config_files returns config_files hash" do
    session = build(:terminal_session, user: @user, session_config: {
      "config_files" => { "CLAUDE.md" => "# Context" }
    })
    assert_equal({ "CLAUDE.md" => "# Context" }, session.config_files)
  end

  test "config_files returns empty hash when absent" do
    session = build(:terminal_session, user: @user, session_config: {})
    assert_equal({}, session.config_files)
  end

  # == Config item attachment ==

  test "accepts config items belonging to the session's project" do
    item = create(:config_item, scope: @project)
    session = build(:terminal_session, user: @user, project: @project, config_items: [ item ])

    assert session.valid?, session.errors.full_messages.to_sentence
  end

  test "rejects a config item from another project" do
    other_project = create(:project, company: @company, owner: @user)
    foreign = create(:config_item, scope: other_project, name: "OTHER_KEY")
    session = build(:terminal_session, user: @user, project: @project, config_items: [ foreign ])

    # By id, not by name: naming another project's config item would leak it.
    refute_predicate session, :valid?
    assert_includes session.errors[:config_items], "must belong to this project (not found: #{foreign.id})"
  end

  test "rejects config items on a project-less session" do
    item = create(:config_item, scope: @project)
    session = build(:terminal_session, user: @user, project: nil, session_type: "auth_setup",
                                       config_items: [ item ])

    refute_predicate session, :valid?
    assert_includes session.errors[:config_items], "must belong to this project (not found: #{item.id})"
  end

  # == BMAD config helpers ==

  test "bmad_enabled? returns true when bmad_enabled is true" do
    session = build(:terminal_session, user: @user, session_config: { "bmad_enabled" => true })
    assert session.bmad_enabled?
  end

  test "bmad_enabled? returns false when bmad_enabled is false" do
    session = build(:terminal_session, user: @user, session_config: { "bmad_enabled" => false })
    assert_not session.bmad_enabled?
  end

  test "bmad_enabled? returns false when bmad_enabled is absent" do
    session = build(:terminal_session, user: @user, session_config: {})
    assert_not session.bmad_enabled?
  end

  test "bmad_enabled? returns false when session_config is nil" do
    session = build(:terminal_session, user: @user, session_config: nil)
    assert_not session.bmad_enabled?
  end

  test "bmad_enabled? returns false for non-boolean truthy values" do
    session = build(:terminal_session, user: @user, session_config: { "bmad_enabled" => "true" })
    assert_not session.bmad_enabled?
  end

  test "bmad_modules returns custom modules when specified" do
    session = build(:terminal_session, user: @user, session_config: {
      "bmad_enabled" => true,
      "bmad_modules" => %w[bmm cis bmb]
    })
    assert_equal %w[bmm cis bmb], session.bmad_modules
  end

  test "bmad_modules defaults to the BMAD 7 method module" do
    [ nil, {} ].each do |config|
      assert_equal %w[method], build(:terminal_session, user: @user, session_config: config).bmad_modules
    end
  end

  # == mode and initial_prompt columns ==

  test "mode defaults to interactive" do
    session = build(:terminal_session, user: @user)
    assert_equal "interactive", session.mode
  end

  test "mode accepts interactive" do
    session = build(:terminal_session, user: @user, mode: "interactive")
    assert session.valid?
    assert_equal "interactive", session.mode
  end

  test "mode accepts non_interactive with prompt" do
    session = build(:terminal_session, user: @user, mode: "non_interactive", initial_prompt: "Do something")
    assert session.valid?
    assert_equal "non_interactive", session.mode
  end

  test "invalid when non_interactive mode without initial_prompt" do
    session = build(:terminal_session, user: @user, mode: "non_interactive")
    assert_not session.valid?
    assert_includes session.errors[:initial_prompt].join, "can't be blank"
  end

  test "invalid when non_interactive mode with blank initial_prompt" do
    session = build(:terminal_session, user: @user, mode: "non_interactive", initial_prompt: "")
    assert_not session.valid?
    assert_includes session.errors[:initial_prompt].join, "can't be blank"
  end

  test "valid with interactive mode and no initial_prompt" do
    session = build(:terminal_session, user: @user, mode: "interactive")
    assert session.valid?
  end

  test "initial_prompt returns configured value" do
    session = build(:terminal_session, user: @user, mode: "non_interactive", initial_prompt: "Refactor the auth module")
    assert_equal "Refactor the auth module", session.initial_prompt
  end

  # == HABTM associations ==

  test "HABTM tools association works" do
    session = create(:terminal_session, user: @user)
    tool1 = create(:tool, scope: @project)
    tool2 = create(:tool, scope: @project, name: "other-tool")
    session.tools << [ tool1, tool2 ]

    assert_equal 2, session.tools.count
    assert_includes session.tools.pluck(:id), tool1.id
    assert_includes session.tools.pluck(:id), tool2.id
  end

  test "HABTM skills association works" do
    session = create(:terminal_session, user: @user)
    skill = create(:skill, scope: @project)
    session.skills << skill

    assert_equal 1, session.skills.count
    assert_includes session.skills.pluck(:id), skill.id
  end

  test "HABTM mcp_servers association works" do
    session = create(:terminal_session, user: @user)
    mcp = create(:mcp_server, scope: @project)
    session.mcp_servers << mcp

    assert_equal 1, session.mcp_servers.count
    assert_includes session.mcp_servers.pluck(:id), mcp.id
  end

  test "configured_agent belongs_to works" do
    agent = Agent.create!(name: "test_agent", title: "Test Agent", persona: "A test persona", scope: @project)
    session = create(:terminal_session, user: @user, configured_agent: agent)

    assert_equal agent.id, session.configured_agent_id
    assert_equal agent, session.configured_agent
  end

  test "configured_agent_id is nil when not set" do
    session = build(:terminal_session, user: @user)
    assert_nil session.configured_agent_id
  end

  # == available_tools ==

  test "available_tools returns tools from HABTM association" do
    tool1 = create(:tool, scope: @project)
    tool2 = create(:tool, scope: @project, name: "other-tool")

    session = create(:terminal_session, user: @user, project: @project)
    session.tools << [ tool1, tool2 ]

    assert_includes session.available_tools, tool1
    assert_includes session.available_tools, tool2
  end

  test "available_tools does not fall back to project tools when none is attached" do
    tool = create(:tool, scope: @project)
    session = create(:terminal_session, user: @user, project: @project)

    assert_not_includes session.available_tools, tool
  end

  test "available_tools holds only plumbing when no project and no tools" do
    session = build(:terminal_session, user: @user, project: nil)
    assert_equal %w[fail_session finish_session list_sub_steps mark_sub_step], session.available_tools.map(&:name).sort
  end

  # == FK CASCADE / NULLIFY tests ==

  test "deleting a Tool cascade-removes session_tools records" do
    session = create(:terminal_session, user: @user)
    tool = create(:tool, scope: @project)
    session.tools << tool

    assert_equal 1, session.tools.count
    tool.destroy!
    session.reload
    assert_equal 0, session.tools.count
  end

  test "deleting a Skill cascade-removes session_skills records" do
    session = create(:terminal_session, user: @user)
    skill = create(:skill, scope: @project)
    session.skills << skill

    assert_equal 1, session.skills.count
    skill.destroy!
    session.reload
    assert_equal 0, session.skills.count
  end

  test "deleting an MCP server cascade-removes session_mcp_servers records" do
    session = create(:terminal_session, user: @user)
    mcp = create(:mcp_server, scope: @project)
    session.mcp_servers << mcp

    assert_equal 1, session.mcp_servers.count
    mcp.destroy!
    session.reload
    assert_equal 0, session.mcp_servers.count
  end

  test "deleting an Agent nullifies configured_agent_id column" do
    agent = Agent.create!(name: "test_agent", title: "Test Agent", persona: "A test persona", scope: @project)
    session = create(:terminal_session, user: @user, configured_agent: agent)

    assert_equal agent.id, session.configured_agent_id
    agent.destroy!
    session.reload
    assert_nil session.configured_agent_id
  end

  # == visibility to other people (#visible_to?) ==

  test "the owner sees their own session whatever their preferences say" do
    owner = create(:user, company: @company, share_active_sessions: false, share_completed_sessions: false)
    session = create(:terminal_session, :agent_session, :running, user: owner, project: @project)

    assert session.visible_to?(owner)
  end

  test "a running session is visible to others only while share_active_sessions is on" do
    owner = create(:user, company: @company, share_active_sessions: true, share_completed_sessions: false)
    other = create(:user, company: @company)
    session = create(:terminal_session, :agent_session, :running, user: owner, project: @project)

    assert session.visible_to?(other)

    owner.update!(share_active_sessions: false)

    assert_equal false, session.reload.visible_to?(other) # rubocop:disable Minitest/RefuteFalse
  end

  test "a finished session is visible to others only while share_completed_sessions is on" do
    owner = create(:user, company: @company, share_active_sessions: false, share_completed_sessions: true)
    other = create(:user, company: @company)
    session = create(:terminal_session, :agent_session, :collected, user: owner, project: @project)

    assert session.visible_to?(other)

    owner.update!(share_completed_sessions: false)

    assert_equal false, session.reload.visible_to?(other) # rubocop:disable Minitest/RefuteFalse
  end

  test "a finishing session is still governed by the ACTIVE preference" do
    owner = create(:user, company: @company, share_active_sessions: false, share_completed_sessions: true)
    other = create(:user, company: @company)
    session = create(:terminal_session, :agent_session, :finishing, user: owner, project: @project)

    assert_equal false, session.visible_to?(other) # rubocop:disable Minitest/RefuteFalse
  end

  test "a failed session is governed by the COMPLETED preference" do
    owner = create(:user, company: @company, share_active_sessions: false, share_completed_sessions: true)
    other = create(:user, company: @company)
    session = create(:terminal_session, :agent_session, :failed, user: owner, project: @project)

    assert session.visible_to?(other)
  end

  test "workflow-step sessions follow the run owner's preferences" do
    owner = create(:user, company: @company, share_active_sessions: false, share_completed_sessions: false)
    other = create(:user, company: @company)
    session = create(:terminal_session, :running, session_type: "workflow_step", user: owner, project: @project)

    assert_not session.visible_to?(other)

    owner.update!(share_active_sessions: true)
    assert session.reload.visible_to?(other)
  end

  test "the visible_to scope agrees with visible_to? for every state, kind and preference" do
    owner = create(:user, company: @company)
    other = create(:user, company: @company)
    states = %w[not_started queued running ready finishing finished failed cancelled]
    sessions = states.product(%w[agent_session workflow_step auth_setup]).map do |state, kind|
      create(:terminal_session, state: state, session_type: kind, user: owner,
                                project: kind == "auth_setup" ? nil : @project)
    end

    [ true, false ].product([ true, false ]).each do |active, completed|
      owner.update!(share_active_sessions: active, share_completed_sessions: completed)
      [ owner, other ].each do |viewer|
        expected = sessions.map(&:reload).select { |s| s.visible_to?(viewer) }.map(&:id)

        assert_equal expected.sort, TerminalSession.where(id: sessions).visible_to(viewer).ids.sort,
                     "viewer=#{viewer == owner ? 'owner' : 'other'} active=#{active} completed=#{completed}"
      end
    end
  end

  test "auth_setup sessions stay owner-only even with both preferences on" do
    owner = create(:user, company: @company, share_active_sessions: true, share_completed_sessions: true)
    other = create(:user, company: @company)
    session = create(:terminal_session, :auth_setup, :running, user: owner)

    assert session.visible_to?(owner)
    assert_equal false, session.visible_to?(other) # rubocop:disable Minitest/RefuteFalse
  end

  test "container access needs BOTH project reachability and the owner's sharing" do
    owner = create(:user, company: @company, share_active_sessions: true)
    collaborator = create(:user, company: @company)
    @project.add_collaborator(collaborator)
    outsider = create(:user, company: @company) # same company, not on the project
    session = create(:terminal_session, :agent_session, :running, user: owner, project: @project)

    assert session.container_accessible_by?(collaborator)
    # visible_to? passes for the outsider — the owner shares — but the proxy has
    # no scoped query behind it, so reachability has to be checked here too.
    assert session.visible_to?(outsider)
    assert_equal false, session.container_accessible_by?(outsider) # rubocop:disable Minitest/RefuteFalse
  end

  test "the owner reaches their own container, including a project-less session" do
    owner = create(:user, company: @company, share_active_sessions: false, share_completed_sessions: false)
    session = create(:terminal_session, :auth_setup, :running, user: owner)

    assert session.container_accessible_by?(owner)
  end

  test "nobody is not a viewer" do
    session = create(:terminal_session, :agent_session, :collected, user: @user, project: @project)

    assert_equal false, session.visible_to?(nil) # rubocop:disable Minitest/RefuteFalse
  end

  # == backwards compatibility ==

  # == strategy resolution ==

  test "strategy returns AgentAuthStrategy for auth_setup" do
    session = create(:terminal_session, :auth_setup, user: @user)
    strategy = session.strategy

    assert_instance_of ContainerStrategies::AgentAuthStrategy, strategy
    assert_equal @user.id, strategy.input[:user_id]
    assert_equal "claude_code", strategy.input[:agent_type]
    assert_equal session.id, strategy.input[:session_id]
    assert_equal session.route_token, strategy.input[:route_token]
  end

  test "strategy returns AgentSessionStrategy for agent_session" do
    session = create(:terminal_session, :agent_session, user: @user)
    strategy = session.strategy

    assert_instance_of ContainerStrategies::AgentSessionStrategy, strategy
    assert_equal session.id, strategy.input[:session_id]
    assert_nil strategy.input[:credential]
  end

  test "strategy resolves credential for agent_session" do
    credential = AgentCredential.create!(
      user: @user, company: @company, agent_type: "claude_code",
      config_data: { "key" => "val" }
    )
    session = create(:terminal_session, :agent_session, user: @user)
    strategy = session.strategy

    assert_equal credential, strategy.input[:credential]
  end

  # The container gets the credential of the session's OWN company. An unscoped read
  # would hand it another tenant's tokens and bill that tenant for what it spends.
  test "strategy never resolves a credential from another company" do
    other_company = create(:company)
    create(:company_membership, user: @user, company: other_company)
    AgentCredential.create!(user: @user, company: other_company, agent_type: "claude_code",
                            config_data: { "key" => "other-tenant" })
    session = create(:terminal_session, :agent_session, user: @user, company: @company)

    assert_nil session.strategy.input[:credential]
  end

  test "strategy picks the credential of the session's company when the user has several" do
    other_company = create(:company)
    create(:company_membership, user: @user, company: other_company)
    AgentCredential.create!(user: @user, company: other_company, agent_type: "claude_code",
                            config_data: { "key" => "other-tenant" })
    mine = AgentCredential.create!(user: @user, company: @company, agent_type: "claude_code",
                                   config_data: { "key" => "mine" })
    session = create(:terminal_session, :agent_session, user: @user, company: @company)

    assert_equal mine, session.strategy.input[:credential]
  end

  test "strategy raises ArgumentError for unsupported session_type" do
    session = build(:terminal_session, user: @user, session_type: "tool_setup", agent_type: nil)

    assert_raises(ArgumentError) { session.strategy }
  end

  # == session-list broadcasts ==

  def broadcasts_during
    sent = []
    recorder = ->(stream, payload) { sent << [ stream, payload ] }
    InertiaCable.on_broadcast(&recorder)
    yield
    sent
  ensure
    InertiaCable.off_broadcast(&recorder)
  end

  def stream_name(*streamables) = InertiaCable::Streams::StreamName.stream_name_from(streamables)

  # One message reaches every subscriber and cannot be redacted per viewer, so
  # it names the session and nothing else: no route token, no URLs, no ticket.
  test "an update tells the company feed, the owner's page and the project list the id, and nothing more" do
    session = create(:terminal_session, :agent_session, :running, user: @user, project: @project)

    sent = broadcasts_during { session.send(:broadcast_session_list_update) }

    assert_equal [ stream_name(@company, :sessions), stream_name(@company, @user, :sessions),
                   stream_name(@project, :sessions_runs) ], sent.map(&:first)
    sent.each { |_, payload| assert_equal({ type: "session_update", id: session.id }, payload) }
  end

  test "a project-less session announces itself to the company it acts for, and no other" do
    company_b = create(:company)
    create(:company_membership, user: @user, company: company_b)
    session = create(:terminal_session, :agent_session, user: @user, project: nil, company: company_b)

    sent = broadcasts_during { session.send(:broadcast_session_list_update) }

    assert_equal [ stream_name(company_b, :sessions), stream_name(company_b, @user, :sessions) ], sent.map(&:first)
  end

  test "a session no list shows announces nothing" do
    session = create(:terminal_session, :auth_setup, user: @user, project: nil, company: @company)

    assert_empty broadcasts_during { session.send(:broadcast_session_list_update) }
  end

  test "a session always records a company, and a project-bound one records the project's" do
    other = create(:company)

    assert_equal @company.id, create(:terminal_session, user: @user, project: @project, company_id: nil).company_id
    mismatched = build(:terminal_session, user: @user, project: @project, company: other)
    assert_not mismatched.valid?
    assert_includes mismatched.errors[:company_id], "must be the project's company"
    orphan = build(:terminal_session, user: @user, project: nil, company_id: nil)
    assert_not orphan.valid?
  end

  # == backwards compatibility ==

  test "auth_setup sessions work with defaults" do
    session = create(:terminal_session, :auth_setup, user: @user, session_config: {})

    assert session.persisted?
    assert_equal({}, session.session_config)
    assert_equal({}, session.config_files)
    assert_nil session.configured_agent_id
    assert_equal 0, session.tools.count
    assert_equal 0, session.skills.count
    assert_equal 0, session.mcp_servers.count
    assert_equal 0, session.config_items.count
  end

  # --- requested_model ---

  test "a standalone session takes an OpenCode model id, which names its provider" do
    assert build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "opencode",
                                    requested_model: "opencode-go/minimax-m4").valid?
    assert_not build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "opencode",
                                        requested_model: "opencode-go/$(id)").valid?
  end

  test "a session on a retired runtime can still change, and no new one can start on it" do
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    session.update_columns(agent_type: "gemini_cli")

    assert session.reload.update(error_message: "Stopped"), session.errors.full_messages.to_sentence

    started = build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "gemini_cli")
    assert_not started.valid?
    assert_includes started.errors[:agent_type], "gemini_cli is not a valid agent type"
  end

  # --- reasoning_effort ---

  test "a standalone session's reasoning effort must be one its runtime takes" do
    assert build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "codex",
                                    requested_model: "gpt-6-sol", reasoning_effort: "ultra").valid?

    session = build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "grok",
                                       requested_model: "grok-build", reasoning_effort: "ultra")
    assert_not session.valid?
    assert_includes session.errors[:reasoning_effort].first, "ultra is not available for grok with model grok-build"
  end

  test "a word that is no reasoning-effort level is rejected with one message" do
    session = build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "kiro_cli",
                                       requested_model: "claude-opus-5.5", reasoning_effort: "turbo")

    assert_not session.valid?
    assert_equal [ "turbo is not available for kiro_cli with model claude-opus-5.5 (choose one of: low, medium, high, xhigh, max)" ],
                 session.errors[:reasoning_effort]
  end

  # session_type is caller-controlled on the public create API, so it grants no exemption.
  test "a workflow step's session is held to the same rule" do
    session = build(:terminal_session, user: @user, project: @project, session_type: "workflow_step",
                                       agent_type: "antigravity_cli", requested_model: "gemini-3.8-flash-high", reasoning_effort: "low")
    assert_not session.valid?
    assert_includes session.errors[:reasoning_effort], "is not available for antigravity_cli with model gemini-3.8-flash-high"

    session = build(:terminal_session, user: @user, project: @project, session_type: "workflow_step",
                                       agent_type: "grok", reasoning_effort: "low")
    assert_not session.valid?
    assert_includes session.errors[:reasoning_effort], "needs an explicitly chosen model"

    session = build(:terminal_session, user: @user, project: @project, session_type: "workflow_step",
                                       agent_type: "grok", requested_model: "grok-build", reasoning_effort: "low")
    assert session.valid?, session.errors.full_messages.to_sentence
  end

  # The credential's default model can change at any time, so a level needs a model
  # chosen explicitly: one set on Default is refused.
  test "a standalone session on the default model refuses a level" do
    %w[cursor_cli kiro_cli].each do |agent_type|
      session = build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: agent_type,
                                         reasoning_effort: "high")

      assert_not session.valid?, agent_type
      assert_includes session.errors[:reasoning_effort], "needs an explicitly chosen model"
    end
  end

  test "a session with a chosen model takes a level" do
    session = build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "kiro_cli",
                                       requested_model: "claude-opus-5.5", reasoning_effort: "high")

    assert session.valid?, session.errors.full_messages.to_sentence
  end

  test "a Cursor session takes no level, whatever its model" do
    session = build(:terminal_session, :agent_session, user: @user, project: @project, agent_type: "cursor_cli",
                                       requested_model: "claude-opus-5-5-high", reasoning_effort: "low")

    assert_not session.valid?
    assert_includes session.errors[:reasoning_effort], "is not available for cursor_cli with model claude-opus-5-5-high"
  end

  test "ended? and ended_state? are true for finished, failed and cancelled only" do
    %w[finished failed cancelled].each do |state|
      assert TerminalSession.ended_state?(state), state
      assert new_session_in_state(state).ended?, state
    end
    %w[not_started queued running ready finishing].each do |state|
      assert_not TerminalSession.ended_state?(state), state
      assert_not new_session_in_state(state).ended?, state
    end
  end

  test "launched? and launched_state? are true for ready and finishing only" do
    %w[ready finishing].each do |state|
      assert TerminalSession.launched_state?(state), state
      assert new_session_in_state(state).launched?, state
    end
    %w[not_started queued running finished failed cancelled].each do |state|
      assert_not TerminalSession.launched_state?(state), state
      assert_not new_session_in_state(state).launched?, state
    end
  end

  test "workflow_step? is true for a workflow step session only" do
    assert TerminalSession.new(session_type: "workflow_step").workflow_step?
    assert_not TerminalSession.new(session_type: "agent_session").workflow_step?
  end

  test "not_ended leaves out the sessions that finished, failed or were cancelled" do
    sessions = %w[running finishing finished failed cancelled].index_with do |state|
      create(:terminal_session, :with_user).tap { |session| session.update_columns(state: state) }
    end

    ids = TerminalSession.where(id: sessions.values.map(&:id)).not_ended.pluck(:id)

    assert_equal [ sessions["running"].id, sessions["finishing"].id ].sort, ids.sort
  end

  test "mark_contact_lost! and clear_contact_lost! set and remove what contact_lost? reads" do
    session = create(:terminal_session, user: @user)
    assert_not session.contact_lost?

    session.mark_contact_lost!(Time.current)
    assert session.reload.contact_lost?

    session.clear_contact_lost!
    assert_not session.reload.contact_lost?
  end

  test "concluded? is true for finished and failed, not for cancelled" do
    assert new_session_in_state("finished").concluded?
    assert new_session_in_state("failed").concluded?
    %w[not_started queued running ready finishing cancelled].each do |state|
      assert_not new_session_in_state(state).concluded?, state
    end
  end

  test "aborted? is true for failed and cancelled, not for finished" do
    assert new_session_in_state("failed").aborted?
    assert new_session_in_state("cancelled").aborted?
    %w[not_started queued running ready finishing finished].each do |state|
      assert_not new_session_in_state(state).aborted?, state
    end
  end

  test "deletable? is true for a session not started or ended, not for one in flight" do
    %w[not_started finished failed cancelled].each do |state|
      assert new_session_in_state(state).deletable?, state
    end
    %w[queued running ready finishing].each do |state|
      assert_not new_session_in_state(state).deletable?, state
    end
  end

  test "auth_setup? and auth_setup_type? are true for an auth_setup session only" do
    assert TerminalSession.new(session_type: "auth_setup").auth_setup?
    assert TerminalSession.auth_setup_type?("auth_setup")
    assert_not TerminalSession.new(session_type: "agent_session").auth_setup?
    assert_not TerminalSession.auth_setup_type?(nil)
  end

  test "agent_session? is true for an agent session only" do
    assert TerminalSession.new(session_type: "agent_session").agent_session?
    assert_not TerminalSession.new(session_type: "workflow_step").agent_session?
  end

  test "workflow_step_type? is true for workflow_step only" do
    assert TerminalSession.workflow_step_type?("workflow_step")
    assert_not TerminalSession.workflow_step_type?("agent_session")
    assert_not TerminalSession.workflow_step_type?(nil)
  end

  test "the state scopes split sessions into ended, not ended and container up" do
    sessions = %w[queued running ready finishing finished failed cancelled].index_with do |state|
      create(:terminal_session, :with_user).tap { |session| session.update_columns(state: state) }
    end
    scope = TerminalSession.where(id: sessions.values.map(&:id))

    assert_equal %w[finished failed cancelled].map { |s| sessions[s].id }.sort, scope.ended.pluck(:id).sort
    assert_equal %w[running ready].map { |s| sessions[s].id }.sort, scope.container_up.pluck(:id).sort
  end

  test "the type scopes pick workflow steps and leave out auth setups" do
    step = create(:terminal_session, :with_user).tap { |session| session.update_columns(session_type: "workflow_step") }
    auth = create(:terminal_session, :with_user).tap { |session| session.update_columns(session_type: "auth_setup") }
    scope = TerminalSession.where(id: [ step.id, auth.id ])

    assert_equal [ step.id ], scope.workflow_steps.pluck(:id)
    assert_equal [ step.id ], scope.not_auth_sessions.pluck(:id)
  end

  test "container_up?, live?, using_runtime? and waiting? and their state predicates read one set each" do
    {
      container_up: %w[running ready],
      live: %w[running ready finishing],
      using_runtime: %w[not_started running ready finishing],
      waiting: %w[not_started queued]
    }.each do |name, states|
      %w[not_started queued running ready finishing finished failed cancelled].each do |state|
        expected = states.include?(state)
        assert_equal expected, TerminalSession.public_send(:"#{name}_state?", state), "#{name}_state? #{state}"
        assert_equal expected, new_session_in_state(state).public_send(:"#{name}?"), "#{name}? #{state}"
      end
    end
  end

  test "the live, using_runtime and waiting scopes and work_sessions pick the sessions their predicates name" do
    sessions = %w[not_started queued running ready finishing finished].index_with do |state|
      create(:terminal_session, :with_user).tap { |session| session.update_columns(state: state) }
    end
    scope = TerminalSession.where(id: sessions.values.map(&:id))
    ids = ->(states) { states.map { |s| sessions[s].id }.sort }

    assert_equal ids.call(%w[running ready finishing]), scope.live.pluck(:id).sort
    assert_equal ids.call(%w[not_started running ready finishing]), scope.using_runtime.pluck(:id).sort
    assert_equal ids.call(%w[not_started queued]), scope.waiting.pluck(:id).sort

    agent = sessions["running"]
    auth = sessions["queued"].tap { |session| session.update_columns(session_type: "auth_setup") }
    step = sessions["ready"].tap { |session| session.update_columns(session_type: "workflow_step") }
    agent.update_columns(session_type: "agent_session")
    assert_equal [ agent.id, step.id ].sort, scope.work_sessions.pluck(:id).sort
    assert_not_includes scope.work_sessions.pluck(:id), auth.id
  end

  # --- waiting_for_runner_machine? ---

  test "waiting_for_runner_machine? is true for a reservation waiting on runner_capacity" do
    admission = admission_waiting_for("runner_capacity")

    assert admission.waiting_for_runner_machine?
    assert admission.terminal_session.waiting_for_runner_machine?
  end

  test "waiting_for_runner_machine? is false for another wait reason" do
    (SessionAdmission::WAIT_REASONS - %w[runner_capacity]).each do |reason|
      admission = admission_waiting_for(reason)

      assert_not admission.waiting_for_runner_machine?, reason
      assert_not admission.terminal_session.waiting_for_runner_machine?, reason
    end
  end

  test "waiting_for_runner_machine? is false for a session without an admission" do
    assert_not create(:terminal_session, :agent_session, user: @user, project: @project).waiting_for_runner_machine?
  end

  test "on_runner_environment? is a runner and an environment of it, and runner_environment_being_built? reads the environment's state" do
    environment = create(:runner_environment, state: "booting")
    on_environment = create(:runner_session, environment: environment)
    waiting = create(:runner_session, environment: environment, runner_environment: nil)
    off_runner = create(:terminal_session, :agent_session, user: @user, project: @project)

    assert on_environment.on_runner_environment?
    assert_not waiting.on_runner_environment?
    assert_not off_runner.on_runner_environment?

    assert on_environment.runner_environment_being_built?
    assert_not waiting.runner_environment_being_built?
    assert_not off_runner.runner_environment_being_built?

    environment.update_columns(state: "idle")
    assert_not on_environment.reload.runner_environment_being_built?
  end

  private

  def admission_waiting_for(reason)
    session = create(:terminal_session, :agent_session, user: @user, project: @project)
    pool = SessionAdmissionPool.create!(key: "project:#{session.project_id}:#{reason}", limit: 10, policy_revision: 1)
    SessionAdmission.create!(terminal_session: session, session_admission_pool: pool, wait_reason: reason)
  end
end
