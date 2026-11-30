# frozen_string_literal: true

require "test_helper"

module Activities
  module Session
    class CleanupStaleActivityTest < ActiveSupport::TestCase
      include ActiveJob::TestHelper

      setup do
        @company = create(:company)
        @user = create(:user, :admin, company: @company)

        @runtime_mock = mock("runtime")
        ContainerRuntime.stubs(:build).returns(@runtime_mock)
        @runtime_mock.stubs(:resolve_container).returns(nil)

        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
        Rails.logger.stubs(:error)

        TemporalService.stubs(:cancel_workflow).returns({ ok: true })
      end

      # == Container Gone → fail! ==

      test "fails running session when container is gone" do
        stale = create(:terminal_session, :running, user: @user,
          started_at: 1.hour.ago, temporal_workflow_id: "wf-stale")
        @runtime_mock.stubs(:resolve_container).with(stale.container_id).returns(nil)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
        stale.reload
        assert_equal "failed", stale.state
        assert_nil stale.container_id
        assert_match(/workflow ended without cleanup/, stale.error_message)
      end

      test "fails running session without started_at using created_at" do
        stale = create(:terminal_session, :running, user: @user,
          started_at: nil, created_at: 1.hour.ago)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
        stale.reload
        assert_equal "failed", stale.state
      end

      test "does not clean up recently started sessions" do
        recent = create(:terminal_session, :running, user: @user,
          started_at: 5.minutes.ago)

        result = run_activity(CleanupStaleActivity)

        assert_equal 0, result[:cleaned_running]
        recent.reload
        assert_equal "running", recent.state
      end

      test "fails ready session when container is gone" do
        stale = create(:terminal_session, :running, user: @user,
          state: "ready", started_at: 26.hours.ago, temporal_workflow_id: "wf-ready")
        @runtime_mock.stubs(:resolve_container).with(stale.container_id).returns(nil)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_ready]
        stale.reload
        assert_equal "failed", stale.state
        assert_nil stale.container_id
      end

      test "does not clean up ready sessions within threshold" do
        active = create(:terminal_session, :running, user: @user,
          state: "ready", started_at: 10.hours.ago)

        result = run_activity(CleanupStaleActivity)

        assert_equal 0, result[:cleaned_ready]
        active.reload
        assert_equal "ready", active.state
      end

      # == Container Alive → full cleanup + finish ==

      test "performs full cleanup and collects when container is alive" do
        stale = create(:terminal_session, :running, user: @user,
          session_type: "agent_session", started_at: 26.hours.ago,
          temporal_workflow_id: "wf-alive")

        container_mock = mock("container")
        @runtime_mock.stubs(:resolve_container).with(stale.container_id).returns(container_mock)

        strategy_mock = mock("strategy")
        strategy_mock.expects(:before_cleanup).once
        strategy_mock.expects(:cleanup).returns({ status: :cleaned_up })
        TerminalSession.any_instance.stubs(:strategy).returns(strategy_mock)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
        stale.reload
        assert_equal "finished", stale.state
        assert_nil stale.container_id
      end

      test "performs full cleanup for auth_setup sessions" do
        stale = create(:terminal_session, :running, user: @user,
          session_type: "auth_setup", started_at: 26.hours.ago)

        container_mock = mock("container")
        @runtime_mock.stubs(:resolve_container).with(stale.container_id).returns(container_mock)

        strategy_mock = mock("strategy")
        strategy_mock.expects(:before_cleanup).once
        strategy_mock.expects(:cleanup).returns({ status: :cleaned_up })
        TerminalSession.any_instance.stubs(:strategy).returns(strategy_mock)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
        stale.reload
        assert_equal "finished", stale.state
      end

      test "falls back to fail when full cleanup raises" do
        stale = create(:terminal_session, :running, user: @user,
          session_type: "agent_session", started_at: 26.hours.ago)

        container_mock = mock("container")
        @runtime_mock.stubs(:resolve_container).with(stale.container_id).returns(container_mock)

        strategy_mock = mock("strategy")
        strategy_mock.stubs(:before_cleanup).raises(StandardError.new("container crashed"))
        TerminalSession.any_instance.stubs(:strategy).returns(strategy_mock)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
        stale.reload
        assert_equal "failed", stale.state
        assert_match(/cleanup failed/, stale.error_message)
      end

      # == Workflow Cancellation ==

      test "attempts to cancel Temporal workflow" do
        stale = create(:terminal_session, :running, user: @user,
          started_at: 1.hour.ago, temporal_workflow_id: "wf-to-cancel")

        TemporalService.expects(:cancel_workflow).with("agent-session-#{stale.id}").returns({ ok: true })

        run_activity(CleanupStaleActivity)
      end

      test "skips cancellation when no workflow_id" do
        create(:terminal_session, :running, user: @user,
          started_at: 1.hour.ago, temporal_workflow_id: nil)

        TemporalService.expects(:cancel_workflow).never

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
      end

      test "continues cleanup even if workflow cancellation fails" do
        stale = create(:terminal_session, :running, user: @user,
          started_at: 1.hour.ago, temporal_workflow_id: "wf-gone")

        TemporalService.stubs(:cancel_workflow)
          .raises(StandardError.new("workflow not found"))

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
        stale.reload
        assert_equal "failed", stale.state
      end

      # == Mixed Scenarios ==

      test "handles mix of alive and gone containers" do
        gone = create(:terminal_session, :running, user: @user,
          started_at: 2.hours.ago)
        @runtime_mock.stubs(:resolve_container).with(gone.container_id).returns(nil)

        alive = create(:terminal_session, :running, user: @user,
          session_type: "agent_session", started_at: 30.hours.ago)
        alive_container = mock("container")
        @runtime_mock.stubs(:resolve_container).with(alive.container_id).returns(alive_container)

        strategy_mock = mock("strategy")
        strategy_mock.expects(:before_cleanup).once
        strategy_mock.expects(:cleanup).returns({ status: :cleaned_up })
        TerminalSession.any_instance.stubs(:strategy).returns(strategy_mock)

        result = run_activity(CleanupStaleActivity)

        assert_equal 2, result[:cleaned_running]
        assert_equal 0, result[:cleaned_ready]

        gone.reload
        alive.reload
        assert_equal "failed", gone.state
        assert_equal "finished", alive.state
      end

      test "ignores sessions in terminal states" do
        create(:terminal_session, user: @user, state: "finished")
        create(:terminal_session, :failed, user: @user)

        result = run_activity(CleanupStaleActivity)

        assert_equal 0, result[:cleaned_running]
        assert_equal 0, result[:cleaned_ready]
        assert_equal 0, result[:cleaned_finishing]
      end

      # == Finishing Stale Recovery ==

      test "fails finishing session stuck past threshold when container is gone" do
        stale = create(:terminal_session, :finishing, user: @user,
          finishing_at: 15.minutes.ago, temporal_workflow_id: "wf-stuck")
        @runtime_mock.stubs(:resolve_container).with(stale.container_id).returns(nil)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_finishing]
        stale.reload
        assert_equal "failed", stale.state
        assert_nil stale.container_id
        assert_match(/workflow ended without cleanup/, stale.error_message)
      end

      # Its checkpoint may take the cleanup phase's whole budget to go up.
      test "a session being suspended is not taken for a stuck finish" do
        suspending = create(:terminal_session, :finishing, user: @user, finishing_at: 15.minutes.ago,
          temporal_workflow_id: "wf-suspending", metadata: { Sessions::Suspension::REQUESTED_KEY => 15.minutes.ago.iso8601 })

        result = run_activity(CleanupStaleActivity)

        assert_equal 0, result[:cleaned_finishing]
        assert_equal "finishing", suspending.reload.state
      end

      test "a suspend that outlived the cleanup budget is reaped like any stuck finish" do
        stuck = create(:terminal_session, :finishing, user: @user, finishing_at: 2.hours.ago,
          temporal_workflow_id: "wf-stuck-suspend", metadata: { Sessions::Suspension::REQUESTED_KEY => 2.hours.ago.iso8601 })
        @runtime_mock.stubs(:resolve_container).with(stuck.container_id).returns(nil)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_finishing]
        assert_equal "failed", stuck.reload.state
      end

      test "completes finishing session stuck past threshold when container is alive" do
        stale = create(:terminal_session, :finishing, user: @user,
          session_type: "agent_session", finishing_at: 15.minutes.ago)

        container_mock = mock("container")
        @runtime_mock.stubs(:resolve_container).with(stale.container_id).returns(container_mock)

        strategy_mock = mock("strategy")
        strategy_mock.expects(:before_cleanup).once
        strategy_mock.expects(:cleanup).returns({ status: :cleaned_up })
        TerminalSession.any_instance.stubs(:strategy).returns(strategy_mock)

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_finishing]
        stale.reload
        assert_equal "finished", stale.state
        assert_nil stale.container_id
      end

      test "does not clean up finishing sessions within threshold" do
        recent = create(:terminal_session, :finishing, user: @user,
          finishing_at: 2.minutes.ago)

        result = run_activity(CleanupStaleActivity)

        assert_equal 0, result[:cleaned_finishing]
        recent.reload
        assert_equal "finishing", recent.state
      end

      test "uses finishing_at, not started_at, for finishing threshold" do
        recent_finishing = create(:terminal_session, :finishing, user: @user,
          started_at: 2.hours.ago, finishing_at: 1.minute.ago)

        result = run_activity(CleanupStaleActivity)

        assert_equal 0, result[:cleaned_finishing]
        recent_finishing.reload
        assert_equal "finishing", recent_finishing.state
      end

      test "sets finished_at on failed sessions" do
        stale = create(:terminal_session, :running, user: @user,
          started_at: 1.hour.ago, finished_at: nil)

        run_activity(CleanupStaleActivity)

        stale.reload
        assert_equal "failed", stale.state
        assert_not_nil stale.finished_at
      end

      # == A session on an external runner ==

      test "a stale runner session that still holds its machine is only failed: the machine stays held and nothing is sent or enqueued" do
        machine, stale = stale_session_holding_a_machine
        @runtime_mock.expects(:resolve_container).never

        result = run_activity(CleanupStaleActivity)

        assert_equal 1, result[:cleaned_running]
        machine.reload
        assert_equal [ "registered", stale.id, nil ], [ machine.state, machine.current_session_id, machine.state_reason ],
                     "the machine is not failed for the session's staleness"
        assert_equal 0, RunnerOperation.count, "nothing was sent to the runner by the sweep"
        assert_empty enqueued_jobs.map { |job| job["job_class"] }.grep(/Runner|Machine|Reset/), "no job is queued for the machine"
        assert_equal "failed", stale.reload.state
      end

      test "the machine a stale session held is then reset by the sweep of abandoned machines, and freed" do
        machine, stale = stale_session_holding_a_machine
        host = ContainerRuntime::FakeHostRunner.new(machine)

        run_activity(CleanupStaleActivity)
        Runners::Core::Allocation.sweep_abandoned!
        Runners::Core::Allocation.sweep_abandoned!

        assert_equal %w[env.reset], host.ops
        machine.reload
        assert_equal [ "registered", nil ], [ machine.state, machine.current_session_id ]
        assert_equal machine, Runners::Core::Allocation.acquire!(create(:runner_session, environment: machine, runner_environment: nil))
        assert_equal "failed", stale.reload.state
      ensure
        host&.stop
      end

      test "the machine a stale session held is failed by the sweep of abandoned machines when its reset fails" do
        machine, stale = stale_session_holding_a_machine
        host = ContainerRuntime::FakeHostRunner.new(machine)
        host.answer_with("env.reset", "status" => "error", "error" => { "class" => "reset_failed", "message" => "volume in use" })

        run_activity(CleanupStaleActivity)
        Runners::Core::Allocation.sweep_abandoned!
        Runners::Core::Allocation.sweep_abandoned!

        machine.reload
        assert_equal [ "failed", nil ], [ machine.state, machine.current_session_id ]
        assert_match(/failed to reset after stale session #{stale.id}: reset_failed: volume in use/, machine.state_reason)
        assert_raises(Runners::Errors::NoEnvironment) do
          Runners::Core::Allocation.acquire!(create(:runner_session, environment: machine, runner_environment: nil))
        end
      ensure
        host&.stop
      end

      test "a stale runner session that holds no machine is failed and leaves the machines alone" do
        machine = create(:runner_environment)
        stale = create(:runner_session, environment: machine, state: "running", started_at: 1.hour.ago,
                                        container_id: "aixle-#{machine.key}-1")

        run_activity(CleanupStaleActivity)

        assert_equal "failed", stale.reload.state
        assert_equal "registered", machine.reload.state
        assert_equal 0, RunnerOperation.count
        assert_empty enqueued_jobs.map { |job| job["job_class"] }.grep(/Runner|Machine|Reset/)
      end

      private

      def stale_session_holding_a_machine
        machine = create(:runner_environment)
        stale = create(:runner_session, environment: machine, state: "running", started_at: 1.hour.ago,
                                        container_id: "aixle-#{machine.key}-1")
        machine.update!(current_session: stale)
        [ machine, stale ]
      end
    end
  end
end
