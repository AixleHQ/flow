# frozen_string_literal: true

require "test_helper"

# A session's Coder workspace locks end with the session, whatever way it ends: the
# container cleanup is not the only thing that releases them.
module Sessions
  class LifecycleCoderLocksTest < ActiveSupport::TestCase
    setup do
      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
      @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
      @locks = Coder::Infrastructure::LockService.new(@integration)
    end

    def ready_session
      create(:terminal_session, user: @user, project: @project, session_type: "workflow_step", state: "ready",
                                container_id: "ctr-1", temporal_workflow_id: "wf-1", started_at: 1.hour.ago)
    end

    def lock!(session, workspace_name: "ws-1")
      @locks.acquire(workspace_name: workspace_name, workspace_id: "#{workspace_name}-uuid",
                     holder: Coder::Holder.session(session.id))
    end

    test "a session killed by a check leaves no Coder lock" do
      session = ready_session
      lock!(session)
      TemporalService.stubs(:send_signal)

      assert Sessions::Lifecycle.fail_if(session, expected_state: "ready", error_message: "stuck")

      assert_not @locks.held?(workspace_name: "ws-1")
    end

    test "a failure recorded without a container cleanup leaves no Coder lock" do
      session = ready_session
      lock!(session)

      Sessions::Lifecycle.record_failure(session, error_message: "Stale session: cleanup failed")

      assert_not @locks.held?(workspace_name: "ws-1")
    end

    test "a cancelled session leaves no Coder lock" do
      session = ready_session
      lock!(session)

      Sessions::Lifecycle.cancel(session)

      assert_not @locks.held?(workspace_name: "ws-1")
    end

    test "another session's lock stays" do
      session = ready_session
      other = ready_session
      lock!(session)
      lock!(other, workspace_name: "ws-2")
      TemporalService.stubs(:send_signal)

      Sessions::Lifecycle.fail_if(session, expected_state: "ready", error_message: "stuck")

      assert @locks.held?(workspace_name: "ws-2")
    end

    test "a state change that does not end the session keeps its lock" do
      session = ready_session
      lock!(session)

      Sessions::Lifecycle.record_finishing(session)

      assert @locks.held?(workspace_name: "ws-1")
    end
  end
end
