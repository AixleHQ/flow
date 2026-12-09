# frozen_string_literal: true

require "test_helper"

module Pages
  class AgentTest < ActiveSupport::TestCase
    include ActionMailer::TestHelper
    include ActiveJob::TestHelper

    setup do
      @company = create(:company)
      @owner = create(:user, company: @company)
      @project = create(:project, company: @company, owner: @owner, interactive_pages_enabled: true)
      @step = create(:step, workflow: create(:workflow, scope: @project))
      @page = create(:page, :published, project: @project, owner: @owner, chat_enabled: true, setup_step: @step)
    end

    def agent_session(state, **attrs)
      create(:terminal_session, :agent_session, user: @owner, project: @project, mode: "interactive", state: state,
                                                metadata: { "page_id" => @page.id }, **attrs)
    end

    def refusal
      assert_raises(Agent::Refused) { Agent.ensure_running(@page) }.message
    end

    test "a page that cannot have an agent says why" do
      @page.update!(state: "paused")
      assert_equal "This page is not live", refusal

      @page.update!(state: "enabled", chat_enabled: false)
      assert_equal "Chat is off on this page", refusal

      @page.update!(chat_enabled: true)
      @project.update!(interactive_pages_enabled: false)
      assert_match(/off for this project/, refusal)
      assert_equal "enabled", @page.reload.state
    end

    test "a start that cannot succeed pauses the page with the reason, so the chat stops showing it starting" do
      create(:page_message, page: @page, state: "queued")
      @step.update!(required_agent_runtime: "codex")

      reason = nil
      assert_no_enqueued_emails { reason = refusal }

      @page.reload
      assert_equal [ "paused", "paused", reason ], [ @page.state, @page.chat_status, @page.paused_reason ]

      @page.update!(state: "enabled", paused_reason: nil, owner: nil)
      assert_match(/no owner to run its agent as/, refusal)
      assert_equal "paused", @page.reload.state
    end

    test "a step with a repository and a skill since archived starts its page agent as the step's own session would" do
      mock_temporal_start
      create(:agent_credential, user: @owner, company: @company, agent_type: "claude_code")
      github = create(:integration, :github, :active, company: @company)
      repository = create(:repository, scope: @project, integration: github)
      archived = create(:skill, scope: @project)
      @step.update!(repository_ids: [ repository.id ], skill_ids: [ archived.id ])
      archived.update!(archived_at: Time.current)

      session = Agent.ensure_running(@page)

      assert session.persisted?
      assert_equal [ [ repository.id ], [ github.id ], [] ],
                   [ session.repository_ids, session.integration_ids, session.skill_ids ]
      assert_equal "enabled", @page.reload.state
    end

    test "a page with no step starts a bare agent on the owner's first runtime, with only the page's own tools" do
      mock_temporal_start
      create(:agent_credential, user: @owner, company: @company, agent_type: "codex")
      @page.update!(setup_step: nil)

      session = Agent.ensure_running(@page)

      assert_equal [ "codex", nil, [], [], [] ],
                   [ session.agent_type, session.configured_agent_id, session.tool_ids, session.skill_ids, session.mcp_server_ids ]
      assert_equal({ @page.id => "edit" }, session.session_pages.pluck(:page_id, :access).to_h)
    end

    test "a step on any runtime answers a page" do
      mock_temporal_start
      create(:agent_credential, user: @owner, company: @company, agent_type: "codex")
      @step.update!(required_agent_runtime: "codex")

      session = Agent.ensure_running(@page)

      assert_equal "codex", session.agent_type
      assert_equal session, @page.reload.current_session
    end

    test "the first message starts an interactive agent session run as the owner, with the page to edit and the App tab closed" do
      mock_temporal_start
      create(:agent_credential, user: @owner, company: @company, agent_type: "claude_code")
      stale = create(:page_message, :delivered, page: @page)
      @page.update!(app_open: true)

      session = nil
      assert_enqueued_with(job: Pages::DeliveryJob, args: [ "messages", @page.id, 0 ]) do
        session = Agent.ensure_running(@page)
      end

      assert session.persisted?
      assert_equal [ @owner, "interactive", "agent_session" ], [ session.user, session.mode, session.session_type ]
      assert_equal @page.id, session.page_agent_page_id
      assert_equal({ @page.id => "edit" }, session.session_pages.pluck(:page_id, :access).to_h)
      assert_equal session, @page.reload.current_session
      assert_not @page.app_open?, "a new container serves nothing until the agent opens the App tab again"
      assert_equal "queued", stale.reload.state

      assert_no_difference -> { TerminalSession.count } do
        assert_equal session, Agent.ensure_running(@page)
      end
    end

    test "a failed agent is restarted once; the second failure pauses the page and tells its owner" do
      mock_temporal_start
      create(:agent_credential, user: @owner, company: @company, agent_type: "claude_code")
      @page.update!(current_session: agent_session(:failed))

      restarted = Agent.ensure_running(@page)
      assert_equal 1, @page.reload.session_failures
      assert_equal restarted, @page.current_session

      put_session_in_state!(restarted, :failed)
      assert_enqueued_email_with PageMailer, :paused, args: [ @page.id ] do
        assert_match(/failed twice/, refusal)
      end
      assert @page.reload.paused?
      assert_nil @page.current_session
    end

    test "a suspended agent wakes as the session that continues it, and its App tab stays open" do
      suspended = agent_session(:suspended)
      woken = agent_session(:running, restored_from_session: suspended)
      @page.update!(current_session: suspended, app_open: true)
      Sessions::Suspension.stubs(:restorable?).with(suspended).returns(true)
      SessionService.expects(:restore).with(session: suspended, user: @owner).returns(woken)

      assert_equal woken, Agent.ensure_running(@page)
      assert @page.reload.app_open?
    end

    test "stop finishes the agent's session, forgets it and closes the App tab" do
      session = agent_session(:running, container_id: "container-1")
      @page.update!(current_session: session, app_open: true)

      Agent.stop(@page)

      assert_equal "finished", session.reload.state
      assert_nil @page.reload.current_session
      assert_not @page.app_open?
    end

    test "reset starts a clean conversation: what was waiting counts as answered and failures are forgotten" do
      queued = create(:page_message, page: @page)
      delivered = create(:page_message, :delivered, page: @page)
      @page.update!(session_failures: 1)

      Agent.reset(@page)

      @page.reload
      assert_equal [ 2, 0 ], [ @page.conversation_number, @page.session_failures ]
      assert_equal %w[answered answered], [ queued.reload.state, delivered.reload.state ]
      assert_equal "none", @page.chat_status
    end
  end
end
