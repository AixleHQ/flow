# frozen_string_literal: true

require "test_helper"

class SessionLaunchRelayTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @project = create(:project, owner: @user, company: @user.companies.first)
    with_scope_defaults(project: 1)
    @session = create(:terminal_session, user: @user, project: @project)
    @admission = SessionAdmissionService.enqueue!(@session)
    SessionAdmissionService.drain!
    SessionService.stubs(:revalidate_admission!)
  end

  test "lost start response retries the same workflow identity and reservation" do
    TemporalService.expects(:start_workflow).with do |_workflow, input, options|
      input[:admission_id] == @admission.id && options[:id] == @session.workflow_id && options[:reject_duplicate]
    end.returns({ ok: false, error: "transport timeout" }, { ok: true, run_id: "existing-run" }).twice
    SessionLaunchRelay.dispatch(@admission)
    assert_nil @admission.reload.released_at
    @admission.update!(claimed_at: 3.minutes.ago)
    SessionLaunchRelay.dispatch(@admission)
    assert_equal "acknowledged", @admission.reload.launch_state
    assert_equal "existing-run", @session.reload.temporal_run_id
    assert_equal 1, SessionAdmission.occupied.count
  end

  test "a launch that keeps failing is given up, with its reason, instead of holding its slot forever" do
    TemporalService.stubs(:start_workflow).returns({ ok: false, error: "namespace not found" })
    TemporalService.stubs(:cancel_workflow).returns({ ok: false, error: "not found" })

    SessionLaunchRelay::MAX_LAUNCH_ATTEMPTS.times do
      SessionLaunchRelay.dispatch(@admission.reload)
      @admission.update!(claimed_at: 3.minutes.ago)
    end
    assert_nil @admission.reload.stop_requested_at

    SessionLaunchRelay.dispatch(@admission.reload)

    assert @admission.reload.stop_requested_at, "the abandoned launch is stopped, so its slot can be released"
    assert_equal "failed", @session.reload.state
    assert_match(/Could not start after #{SessionLaunchRelay::MAX_LAUNCH_ATTEMPTS} attempts: .*namespace not found/, @session.error_message)
  end

  test "the launch path refreshes agent credentials before building a manifest" do
    SessionService.unstub(:revalidate_admission!)
    # Preflight only CHECKS a credential; a workflow-step container that starts
    # on a token minutes from expiry fails halfway through its own run.
    SessionService.expects(:revalidate_admission!)
                  .with { |session, **kwargs| session.id == @session.id && kwargs[:refresh_tokens] == true }
                  .raises(SessionAdmissionService::Stopped, "checked")
    TemporalService.expects(:start_workflow).never

    SessionLaunchRelay.dispatch(@admission)
  end

  test "a queued agent login is not blocked by the credential it exists to replace" do
    SessionService.unstub(:revalidate_admission!)
    broken = create(:agent_credential, user: @user, company: @user.companies.first,
                    agent_type: "claude_code", status: "error")
    @session.update!(session_type: "agent_session", agent_type: broken.agent_type)

    # A normal session behind a broken credential is stopped at the gate...
    assert_raises(AgentCredential::PreflightError) { SessionService.revalidate_admission!(@session.reload) }

    # ...but the login that exists to replace it must get through, or the queue
    # traps the user with no way to fix the thing blocking them.
    @session.update!(session_type: "auth_setup")
    assert_nothing_raised { SessionService.revalidate_admission!(@session.reload) }
  end

  test "a step that gets a worker on a login on a quota hold is refused before its container starts" do
    SessionService.unstub(:revalidate_admission!)
    @user.update!(name: "Dana Reyes")
    held = create(:agent_credential, user: @user, company: @user.companies.first, agent_type: "kiro_cli",
                                     quota_exhausted_until: 2.weeks.from_now)
    workflow = create(:workflow, scope: @project)
    run = create(:workflow_run, :running, project: @project, workflow: workflow, user: @user)
    step_run = create(:step_run, workflow_run: run, step: create(:step, workflow: workflow), terminal_session: @session)
    @session.update!(session_type: "workflow_step", agent_type: "kiro_cli", metadata: { "step_run_id" => step_run.id })
    TemporalService.expects(:start_workflow).never
    WorkflowService.expects(:notify_container_finished).with { |**kwargs| kwargs[:step_run] == step_run }.at_least_once

    SessionLaunchRelay.dispatch(@admission)

    # Failed, so the run completes the step as a quota stop instead of cancelling itself.
    assert_equal "failed", @session.reload.state
    assert_equal AgentCredential::QuotaHeld.new(held).message, @session.error_message
    assert_match(/\AKiro CLI account limit reached: Dana Reyes's account is on hold until /, @session.error_message)
    assert @admission.reload.released_at

    # A session a person starts by hand gets through: the CLI tells them.
    by_hand = create(:terminal_session, user: @user, project: @project, session_type: "agent_session", agent_type: "kiro_cli")
    assert_nothing_raised { SessionService.revalidate_admission!(by_hand) }
  end

  # Production, 2026-09-09: nine "Verify the story on real staging" steps were
  # refused over three and a half hours because one project-shared Sentry grant
  # had expired. Every one of them ended as a bare `cancelled` with an empty
  # error, and the only trace of the reason lived on the admission, which no
  # screen reads.
  test "a connection the launch was refused over is named on the session" do
    project = create(:project, company: @user.companies.first, owner: @user)
    server = create(:mcp_server, :custom, scope: project, transport: :sse,
                    auth_type: :oauth, credential_scope: :per_user, name: "Sentry")
    SessionService.stubs(:revalidate_admission!)
                  .raises(Oauth::PreflightError.new([ { mcp_server_id: server.id, name: server.name,
                                                        connect_url: "/oauth/mcp/#{server.id}/connect" } ]))
    TemporalService.expects(:start_workflow).never

    SessionLaunchRelay.dispatch(@admission)

    assert_equal "cancelled", @session.reload.state
    assert_equal "Connect required before launching: Sentry", @session.error_message
    assert_equal "Connect required before launching: Sentry", @admission.reload.last_error
  end

  test "failed preflight releases a reservation when no start was attempted" do
    SessionService.stubs(:revalidate_admission!).raises(SessionAdmissionService::Stopped, "Access revoked")
    TemporalService.expects(:start_workflow).never
    SessionLaunchRelay.dispatch(@admission)
    assert @admission.reload.released_at
    assert_equal "cancelled", @session.reload.state
  end
end
