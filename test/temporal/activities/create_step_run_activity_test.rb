# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class CreateStepRunActivityTest < ActiveSupport::TestCase
      setup do
        @company = create(:company)
        @user = create(:user, company: @company)
        @project = create(:project, company: @company, owner: @user)
        @workflow = create(:workflow, scope: @project)
        @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
        @step = create(:step, workflow: @workflow)

        Rails.logger.stubs(:info)
        Rails.logger.stubs(:warn)
        Rails.logger.stubs(:error)
      end

      test "creates a new step_run when none exists" do
        result = nil
        assert_difference -> { @run.step_runs.count }, 1 do
          result = run_activity(CreateStepRunActivity,
            { "workflow_run_id" => @run.id, "step_id" => @step.id })
        end

        step_run = StepRun.find(result["step_run_id"])
        assert_equal @run, step_run.workflow_run
        assert_equal @step, step_run.step
        assert step_run.pending?
      end

      test "is idempotent: returns the existing step_run without creating a duplicate" do
        existing = create(:step_run, workflow_run: @run, step: @step)

        result = nil
        assert_no_difference -> { @run.step_runs.count } do
          result = run_activity(CreateStepRunActivity,
            { "workflow_run_id" => @run.id, "step_id" => @step.id })
        end

        assert_equal existing.id, result["step_run_id"]
      end

      test "force_new creates a brand new step_run even when one already exists" do
        existing = create(:step_run, :completed, workflow_run: @run, step: @step)

        result = nil
        assert_difference -> { @run.step_runs.count }, 1 do
          result = run_activity(CreateStepRunActivity,
            { "workflow_run_id" => @run.id, "step_id" => @step.id, "force_new" => true })
        end

        new_step_run = StepRun.find(result["step_run_id"])
        assert_not_equal existing.id, new_step_run.id
        assert_equal @step, new_step_run.step
        assert new_step_run.pending?
      end

      test "a retried force_new returns the attempt its lost first try already made" do
        create(:step_run, :failed, workflow_run: @run, step: @step)
        input = { "workflow_run_id" => @run.id, "step_id" => @step.id, "force_new" => true }
        made = run_activity(CreateStepRunActivity, input)["step_run_id"]

        result = nil
        assert_no_difference -> { @run.step_runs.count } do
          result = run_activity(CreateStepRunActivity, input, attempt: 2)
        end

        assert_equal made, result["step_run_id"]
      end

      test "a retried force_new makes a new attempt when the last one has already started" do
        create(:step_run, :failed, workflow_run: @run, step: @step)
        input = { "workflow_run_id" => @run.id, "step_id" => @step.id, "force_new" => true }
        StepRun.find(run_activity(CreateStepRunActivity, input)["step_run_id"]).mark_running!

        assert_difference -> { @run.step_runs.count }, 1 do
          run_activity(CreateStepRunActivity, input, attempt: 2)
        end
      end

      test "a first try of force_new makes a new attempt even when the last one is untouched" do
        untouched = create(:step_run, workflow_run: @run, step: @step)

        result = nil
        assert_difference -> { @run.step_runs.count }, 1 do
          result = run_activity(CreateStepRunActivity,
            { "workflow_run_id" => @run.id, "step_id" => @step.id, "force_new" => true })
        end

        assert_not_equal untouched.id, result["step_run_id"]
      end

      test "without force_new it returns the step's first attempt" do
        first = create(:step_run, :failed, workflow_run: @run, step: @step)
        create(:step_run, workflow_run: @run, step: @step, retry_count: 1)

        result = run_activity(CreateStepRunActivity, { "workflow_run_id" => @run.id, "step_id" => @step.id })

        assert_equal first.id, result["step_run_id"]
      end

      # get_step_run reports both.
      test "a retry knows which attempt it is and what the earlier ones failed with" do
        first = create(:step_run, workflow_run: @run, step: @step)
        first.mark_failed!("container exited 137", error_category: :oom)
        second = StepRun.find(run_activity(CreateStepRunActivity,
          { "workflow_run_id" => @run.id, "step_id" => @step.id, "force_new" => true })["step_run_id"])
        second.mark_failed!("tests failed")

        third = StepRun.find(run_activity(CreateStepRunActivity,
          { "workflow_run_id" => @run.id, "step_id" => @step.id, "force_new" => true })["step_run_id"])

        assert_equal 1, second.retry_count
        assert_equal 2, third.retry_count
        assert_equal [ "container exited 137", "tests failed" ], third.error_history.map { |e| e["error"] }
        assert_equal [ first.id, second.id ], third.error_history.map { |e| e["step_run_id"] }
        assert_equal "oom", third.error_history.first["error_category"]
      end
    end
  end
end
