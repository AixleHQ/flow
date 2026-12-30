# frozen_string_literal: true

require "test_helper"

module Api
  module V1
    class TerminalSessionsControllerTest < ActionController::TestCase
      setup do
        @company = create(:company)
        @user = create(:user, :onboarding_completed, company: @company)
        @project = create(:project, company: @company, owner: @user)
        sign_in @user
      end

      test "a cookie from before database sessions becomes a session the server can end" do
        ts = create(:terminal_session, user: @user, project: @project, state: "ready")

        get :show, params: { id: ts.id }
        assert_response :success
        adopted = UserSession.find(session[:user_session_id])
        assert_equal @user, adopted.user

        adopted.revoke!
        get :show, params: { id: ts.id }
        assert_response :unauthorized
      end

      test "a cookie from before database sessions is refused once its user has signed out everywhere" do
        ts = create(:terminal_session, user: @user, project: @project, state: "ready")
        UserSession.revoke_all_for!(@user)

        get :show, params: { id: ts.id }

        assert_response :unauthorized
        assert_nil session[:user_session_id], "nothing may be adopted after sign-out everywhere"
      end

      test "show returns session json" do
        ts = create(:terminal_session, user: @user, project: @project, state: "ready")

        get :show, params: { id: ts.id }

        assert_response :success
      end

      test "create refuses a runner of another project with 403 (DESIGN.md 12.4 step 13)" do
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        other_project = create(:project, company: @company, owner: @user)
        runner = create(:runner, :project_runner, company: @company, project: other_project, created_by: @user)

        with_feature(:external_runners, true, company: @company) do
          post :create, params: { terminal_session: { session_type: "agent_session", agent_type: "claude_code",
                                                      project_id: @project.id, mode: "non_interactive",
                                                      initial_prompt: "go", runner_id: runner.id } }
        end

        assert_response :forbidden
        assert_equal "Runner #{runner.id} is not available to project #{@project.name}.", response.parsed_body["message"]
        assert_equal 0, TerminalSession.count
      end

      test "create answers a runner refused for another reason with 422" do
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        runner = create(:runner, company: @company, created_by: @user)

        post :create, params: { terminal_session: { session_type: "agent_session", agent_type: "claude_code",
                                                    project_id: @project.id, mode: "non_interactive",
                                                    initial_prompt: "go", runner_id: runner.id } }

        assert_response :unprocessable_entity
        assert_equal "External runners are not enabled for this company.", response.parsed_body["message"]
      end

      test "create returns created session" do
        mock_temporal_start
        SessionService.stubs(:create_and_start).returns(
          create(:terminal_session, :running, user: @user, project: @project)
        )

        post :create, params: {
          terminal_session: {
            session_type: "agent_session",
            agent_type: "claude_code",
            project_id: @project.id
          }
        }

        assert_response :created
      end

      test "create persists session_config with bmad flags" do
        mock_temporal_start
        captured = nil
        SessionService.stubs(:create_and_start).with do |**kwargs|
          captured = kwargs[:params]
          true
        end.returns(create(:terminal_session, :running, user: @user, project: @project))

        post :create, body: {
          terminal_session: {
            session_type: "agent_session",
            agent_type: "claude_code",
            project_id: @project.id,
            session_config: { bmad_enabled: true, bmad_modules: %w[bmm cis] }
          }
        }.to_json, as: :json

        assert_response :created
        assert captured[:session_config]["bmad_enabled"]
        assert_equal %w[bmm cis], captured[:session_config]["bmad_modules"]
      end

      test "create passes the requested reasoning effort through to the session" do
        mock_temporal_start
        captured = nil
        SessionService.stubs(:create_and_start).with do |**kwargs|
          captured = kwargs[:params]
          true
        end.returns(create(:terminal_session, :running, user: @user, project: @project))

        post :create, body: {
          terminalSession: { sessionType: "agent_session", agentType: "claude_code", projectId: @project.id,
                             requestedModel: "claude-opus-5", reasoningEffort: "high" }
        }.to_json, as: :json

        assert_response :created
        assert_equal "high", captured[:reasoning_effort]
      end

      # session_type is the caller's choice here, so workflow_step grants no exemption.
      test "create refuses a level the runtime does not take, whatever the session type" do
        create(:agent_credential, user: @user, company: @company, agent_type: "kiro_cli")

        %w[agent_session workflow_step].each do |session_type|
          assert_no_difference -> { TerminalSession.count } do
            post :create, body: {
              terminalSession: { sessionType: session_type, agentType: "kiro_cli", projectId: @project.id,
                                 requestedModel: "claude-opus-5.5", reasoningEffort: "ultra" }
            }.to_json, as: :json
          end

          assert_response :unprocessable_entity
          assert_includes JSON.parse(response.body)["message"],
                          "Reasoning effort ultra is not available for kiro_cli with model claude-opus-5.5 (choose one of: low, medium, high, xhigh, max)"
          assert_equal "validation_failed", JSON.parse(response.body)["code"]
        end
      end

      test "create returns 422 with connect links when the OAuth preflight blocks launch" do
        SessionService.stubs(:create_and_start).raises(
          Oauth::PreflightError.new([ { mcp_server_id: 5, name: "Sentry", connect_url: "/oauth/mcp/5/connect" } ])
        )

        post :create, params: {
          terminal_session: { session_type: "agent_session", agent_type: "claude_code", project_id: @project.id }
        }

        assert_response :unprocessable_entity
        body = JSON.parse(response.body)
        assert_equal "reauth_required", body["code"]
        assert_equal "/oauth/mcp/5/connect", body.dig("details", "connections", 0, "connect_url")
        assert_equal 1, body.dig("details", "connections").size
        assert_equal "/oauth/mcp/5/connect", body.dig("details", "connections", 0, "connect_url")
      end

      test "create refuses a member with no agent credentials and says to connect one" do
        assert_no_difference -> { TerminalSession.count } do
          post :create, params: {
            terminal_session: { session_type: "agent_session", agent_type: "claude_code", project_id: @project.id }
          }
        end

        assert_response :unprocessable_entity
        assert_equal "No agent credentials. Connect an agent in Profile settings to run workflows.",
                     JSON.parse(response.body)["message"]
      end

      test "destroy removes finished session" do
        ts = create(:terminal_session, user: @user, project: @project, state: "finished")

        delete :destroy, params: { id: ts.id }

        assert_response :success
      end

      test "finish returns session json" do
        ts = create(:terminal_session, :running, user: @user, project: @project)
        Sessions::Lifecycle.stubs(:finish)

        post :finish, params: { id: ts.id }

        assert_response :success
      end

      # == someone else's session ==

      def colleague_session(project: @project, owner: create(:user, :onboarding_completed, company: @company), **attrs)
        create(:terminal_session, :running, user: owner, project: project, mode: "interactive", state: "ready",
                                            temporal_workflow_id: "wf-1", **attrs)
      end

      def colleague_step(run_owner: create(:user, :onboarding_completed, company: @company))
        run = create(:workflow_run, project: @project, user: run_owner)
        colleague_session(owner: run_owner, session_type: "workflow_step").tap do |session|
          create(:step_run, workflow_run: run, terminal_session: session, state: "running")
        end
      end

      test "a company admin suspends a colleague's session, on the record" do
        TemporalService.stubs(:send_signal)
        admin = create(:user, :admin, :onboarding_completed, company: @company)
        sign_in admin
        [ colleague_session(session_type: "agent_session"), colleague_step ].each do |session|
          post :suspend, params: { id: session.id }

          assert_response :success
          assert_equal "finishing", session.reload.state
          assert_equal admin, Sessions::Suspension.requested_by(session)
        end
      end

      test "a colleague who is not an admin suspends nobody else's session" do
        employee = create(:user, :employee, :onboarding_completed, company: @company)
        @project.add_collaborator(employee)
        sign_in employee
        session = colleague_session(session_type: "agent_session")

        post :suspend, params: { id: session.id }

        assert_response :not_found
        assert_equal "ready", session.reload.state
      end

      test "a session of a project hidden from the admin is not found" do
        colleague = create(:user, :onboarding_completed, company: @company)
        sandbox = create(:project, company: @company, owner: colleague, visibility: "private")
        session = colleague_session(project: sandbox, owner: colleague, session_type: "agent_session")
        sign_in create(:user, :admin, :onboarding_completed, company: @company)

        post :suspend, params: { id: session.id }

        assert_response :not_found
        assert_equal "ready", session.reload.state
      end

      test "a company admin finishes the step of a colleague's run, as the run's page offers" do
        TemporalService.stubs(:send_signal)
        session = colleague_step
        sign_in create(:user, :admin, :onboarding_completed, company: @company)

        post :finish, params: { id: session.id }

        assert_response :success
        assert_equal "finishing", session.reload.state
      end

      test "finishing a session outside a run stays its owner's, and a run's step its controllers'" do
        sign_in create(:user, :admin, :onboarding_completed, company: @company)
        solo = colleague_session(session_type: "agent_session")
        post :finish, params: { id: solo.id }
        assert_response :not_found

        employee = create(:user, :employee, :onboarding_completed, company: @company)
        @project.add_collaborator(employee)
        sign_in employee
        step = colleague_step
        post :finish, params: { id: step.id }
        assert_response :not_found
        assert_equal %w[ready ready], [ solo, step ].map { |session| session.reload.state }
      end

      test "terminal_log streams the captured log for a finished session" do
        ts = create(:terminal_session, user: @user, project: @project, state: "finished")
        body = "\e[31mred\e[0m output"
        io = StringIO.new(body)
        io.define_singleton_method(:original_filename) { "terminal_output.log" }
        SessionLog.create!(terminal_session: ts, name: "terminal_output.log", file: io,
                           file_size: body.bytesize, content_type: "text/plain; charset=utf-8")

        get :terminal_log, params: { id: ts.id }

        assert_response :success
        assert_includes response.body, "red"
      end

      test "terminal_log returns 404 when the session has no terminal log" do
        ts = create(:terminal_session, user: @user, project: @project, state: "finished")

        get :terminal_log, params: { id: ts.id }

        assert_response :not_found
      end

      test "chat returns a finished chat session as a conversation" do
        ts = create(:terminal_session, user: @user, project: @project, state: "finished", interface: "chat")
        body = { at: "2026-12-14T10:00:00.000Z",
                 update: { sessionUpdate: "user_message_chunk", content: { type: "text", text: "Summarize the notes" } } }.to_json
        io = StringIO.new(body)
        io.define_singleton_method(:original_filename) { Sessions::Chat::Bridge::LOG_NAME }
        SessionLog.create!(terminal_session: ts, name: Sessions::Chat::Bridge::LOG_NAME, file: io, file_size: body.bytesize,
                           content_type: "application/x-ndjson")

        get :chat, params: { id: ts.id }

        assert_response :success
        json = response.parsed_body
        assert_equal "ok", json["status"]
        assert_equal [ "Summarize the notes" ], json["entries"].map { |e| e["text"] }
      end

      test "chat returns 404 for a session that ran its CLI's own terminal" do
        ts = create(:terminal_session, user: @user, project: @project, state: "finished", interface: "terminal")

        get :chat, params: { id: ts.id }

        assert_response :not_found
      end

      test "chat_message sends the owner's message to their agent" do
        runtime = stub_container_runtime
        ts = create(:terminal_session, user: @user, project: @project, state: "ready", container_id: "ctr-chat",
                                       interface: "chat")
        runtime.answer_exec(Sessions::Chat::Bridge::DIR, stdout: { state: "ready" }.to_json)

        post :chat_message, params: { id: ts.id, text: "Add a test" }

        assert_response :no_content
        assert_includes runtime.execs.last, "Add a test"
      ensure
        cleanup_runtime_overrides
      end

      test "chat_message says why when the agent is in the middle of a turn" do
        runtime = stub_container_runtime
        ts = create(:terminal_session, user: @user, project: @project, state: "ready", container_id: "ctr-chat",
                                       interface: "chat")
        runtime.answer_exec(Sessions::Chat::Bridge::DIR, stdout: { state: "working" }.to_json)

        post :chat_message, params: { id: ts.id, text: "Add a test" }

        assert_response :conflict
        assert_equal "chat_busy", response.parsed_body["code"]
        assert_match(/still working/, response.parsed_body["message"])
      ensure
        cleanup_runtime_overrides
      end

      # Anyone the owner shares the session with can read its chat; writing to the agent is the owner's.
      test "chat_message and chat_stop do not reach someone else's session" do
        other = create(:user, :onboarding_completed, company: @company)
        ts = create(:terminal_session, user: other, project: @project, state: "ready", container_id: "ctr-chat",
                                       interface: "chat")

        post :chat_message, params: { id: ts.id, text: "Add a test" }
        assert_response :not_found

        post :chat_stop, params: { id: ts.id }
        assert_response :not_found
      end

      test "terminal_log returns 404 for a non-terminal session" do
        ts = create(:terminal_session, :running, user: @user, project: @project)

        get :terminal_log, params: { id: ts.id }

        assert_response :not_found
      end

      # === viewer (read-only) enforcement ===

      class ViewerTest < ActionController::TestCase
        tests Api::V1::TerminalSessionsController

        setup do
          @company = create(:company)
          @owner = create(:user, :onboarding_completed, company: @company)
          @project = create(:project, company: @company, owner: @owner)
          @viewer = create(:user, :viewer, company: @company, email: "client@ext.com")
          @project.add_collaborator(@viewer)
          sign_in @viewer
        end

        test "viewer cannot launch an agent session" do
          post :create, params: {
            terminal_session: { session_type: "agent_session", agent_type: "claude_code", project_id: @project.id }
          }
          assert_response :forbidden
        end

        test "viewer cannot finish a session" do
          ts = create(:terminal_session, :running, user: @viewer, project: @project)
          post :finish, params: { id: ts.id }
          assert_response :forbidden
        end

        test "viewer can read own session" do
          ts = create(:terminal_session, user: @viewer, project: @project, state: "ready")
          get :show, params: { id: ts.id }
          assert_response :success
        end
      end
    end
  end
end
