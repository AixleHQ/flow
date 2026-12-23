# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class LaunchStepSessionActivityTest < ActiveSupport::TestCase
      include ActiveJob::TestHelper
      include BetweenQueries

      setup do
        @company = create(:company)
        @user = create(:user, company: @company)
        @project = create(:project, company: @company, owner: @user)
        workflow = create(:workflow, scope: @project)
        @run = create(:workflow_run, :running, project: @project, workflow: workflow, user: @user)
        @step_run = create(:step_run, workflow_run: @run, step: create(:step, workflow: workflow))
      end

      test "a launched step that waits for its owner's decision puts it in their Inbox" do
        SessionService.stubs(:create_for_workflow_step).returns(create(:terminal_session, user: @user, project: @project))
        auto = create(:step, workflow: @run.workflow, allow_non_interactive: true)
        mixed = create(:workflow_run, :running, :mixed, project: @project, workflow: @run.workflow, user: @user,
                                                        step_overrides: { auto.id.to_s => { "auto_run" => false } })
        launched = [
          @step_run,
          create(:step_run, workflow_run: create(:workflow_run, :running, :non_interactive, project: @project,
                                                                          workflow: @run.workflow, user: @user),
                            step: auto),
          create(:step_run, workflow_run: create(:workflow_run, :running, :mixed, project: @project,
                                                                          workflow: @run.workflow, user: @user),
                            step: auto),
          create(:step_run, workflow_run: mixed, step: auto)
        ]

        perform_enqueued_jobs(only: Notifications::FanOutJob) do
          launched.each { |step_run| run_activity(LaunchStepSessionActivity, { "step_run_id" => step_run.id }) }
        end

        assert_equal [ launched[0], launched[3] ].map(&:id),
                     Notification.where(user: @user, kind: "step.awaiting_decision").order(:id).pluck(:subject_id)
      end

      test "an expired agent login fails the step as an expected, final error" do
        create(:agent_credential, :errored, user: @user, company: @company, agent_type: "claude_code")

        error = assert_raises(Temporalio::Error::ApplicationError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id })
        end

        assert_equal "PreflightError", error.type
        assert error.non_retryable
        assert_equal TemporalExceptions::BENIGN, error.category
        assert_match(/login has expired/, @step_run.reload.error_message)
      end

      test "a step skipped while its launch was refused does not fail" do
        create(:agent_credential, :errored, user: @user, company: @company, agent_type: "claude_code")

        result = after_loading_step_runs(-> { StepRun.find(@step_run.id).mark_skipped!("Not needed") }) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id })
        end

        assert_equal({ "terminal_session_id" => nil, "step_run_id" => @step_run.id }, result)
      end

      test "a run cancelled before its step launched is an expected, final error" do
        @run.update!(stop_requested_at: Time.current)

        error = assert_raises(Temporalio::Error::ApplicationError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id })
        end

        assert_match(/Workflow cancelled/, error.message)
        assert error.non_retryable
        assert_equal TemporalExceptions::BENIGN, error.category
        assert_nil @step_run.reload.terminal_session
      end

      test "a launch that fails on its last try fails the step and its queued session" do
        @step_run.mark_running!
        TemporalService.stubs(:send_signal).returns(ok: true)
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        SessionLaunchRelay.stubs(:dispatch).raises(StandardError, "relay down")

        error = assert_raises(StandardError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id }, attempt: 5, max_attempts: 5)
        end

        assert_match(/relay down/, error.message)
        message = "The step's session could not be launched: relay down"
        assert_equal [ "failed", message ], [ @step_run.reload.state, @step_run.error_message ]
        assert_equal "failed", @step_run.terminal_session.state
        assert @step_run.terminal_session.session_admission.released_at.present?
        assert_equal "running", @run.reload.state
      end

      test "a launch that fails with tries left leaves the step to the next one" do
        @step_run.mark_running!
        TemporalService.stubs(:send_signal).returns(ok: true)
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        SessionLaunchRelay.stubs(:dispatch).raises(StandardError, "relay down")

        assert_raises(StandardError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id }, attempt: 4, max_attempts: 5)
        end

        session = @step_run.reload.terminal_session
        assert_equal [ "running", "queued" ], [ @step_run.state, session.state ]

        SessionLaunchRelay.unstub(:dispatch)
        result = run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id }, attempt: 5, max_attempts: 5)

        assert_equal session.id, result["terminal_session_id"]
      end

      test "a launch refused because the company is suspended fails the step" do
        @step_run.mark_running!
        TemporalService.stubs(:send_signal).returns(ok: true)
        @company.update_column(:state, "suspended")

        error = assert_raises(Temporalio::Error::ApplicationError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id }, attempt: 1)
        end

        assert error.non_retryable
        assert_equal "failed", @step_run.reload.state
        assert_match(/cannot run sessions/, @step_run.error_message)
      end

      test "a launch refused because the run was cancelled leaves the step to the cancel" do
        @step_run.mark_running!
        TemporalService.stubs(:send_signal).returns(ok: true)
        @run.update!(stop_requested_at: Time.current)

        assert_raises(Temporalio::Error::ApplicationError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id })
        end

        assert_equal "running", @step_run.reload.state
      end

      test "a step skipped while its last launch try fails does not fail the run" do
        @step_run.mark_running!
        TemporalService.stubs(:send_signal).returns(ok: true)
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        SessionLaunchRelay.stubs(:dispatch)
                          .with { StepRun.find(@step_run.id).mark_skipped!("Not needed") || true }
                          .raises(StandardError, "relay down")

        result = run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id }, attempt: 5, max_attempts: 5)

        assert_equal({ "terminal_session_id" => nil, "step_run_id" => @step_run.id }, result)
        assert_equal "skipped", @step_run.reload.state
      end

      test "an invalid record while the session is built fails the step on the first try" do
        @step_run.mark_running!
        TemporalService.stubs(:send_signal).returns(ok: true)
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        Versions::LaunchRecord.stubs(:record!).raises(ActiveRecord::RecordInvalid)

        error = assert_raises(Temporalio::Error::ApplicationError) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id }, attempt: 1, max_attempts: 5)
        end

        assert error.non_retryable
        assert_equal "failed", @step_run.reload.state
        assert_nil @step_run.terminal_session
      end

      test "a step skipped before it launched gets no session and does not fail" do
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        @step_run.mark_skipped!("Not needed")

        result = assert_no_difference(-> { TerminalSession.count }) do
          run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id })
        end

        assert_equal({ "terminal_session_id" => nil, "step_run_id" => @step_run.id }, result)
      end

      test "a refused runner fails the step and the run's reason, comments on the task, and is not retried" do
        create(:agent_credential, user: @user, company: @company, agent_type: "claude_code")
        runner = create(:runner, company: @company, created_by: @user, name: "Prod VPC")
        board = create(:board, project: @project)
        task = create(:board_task, board: board, board_column: create(:board_column, board: board))
        @run.update!(runner: runner, board_task: task)
        @step_run.update!(runner: runner)
        runner.disable!

        error = with_feature(:external_runners, true, company: @company) do
          assert_raises(Temporalio::Error::ApplicationError) do
            run_activity(LaunchStepSessionActivity, { "step_run_id" => @step_run.id })
          end
        end

        message = "Runner \"Prod VPC\" is disabled. Re-enable it or pick another runner on the workflow."
        assert error.non_retryable
        assert_equal "RunnerRefused", error.type
        assert_equal [ "failed", message ], [ @step_run.reload.state, @step_run.error_message ]
        assert_equal "runner_unavailable", @run.reload.failure_reason
        assert_match(/failed: #{Regexp.escape(message)}/, task.task_comments.sole.body)
        assert_nil @step_run.terminal_session
      end
    end
  end
end
