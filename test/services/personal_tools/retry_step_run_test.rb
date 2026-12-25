# frozen_string_literal: true

require "test_helper"

module PersonalTools
  class RetryStepRunTest < ActiveSupport::TestCase
    setup do
      TemporalWorkflowRegistry.stubs(:start_workflow_execution).returns(ok: true)

      @user = create(:user, :with_company)
      @company = @user.companies.first
      @project = create(:project, owner: @user, company: @company)
      @workflow = create(:workflow, scope: @project)
      @step = create(:step, workflow: @workflow, position: 1)
      @run = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user)
      create(:agent_credential, user: @user, company: @company)
    end

    def execute(project_id: @project.id, run_id: @run.id)
      RetryStepRun.new(params: { project_id: project_id, run_id: run_id }, user: @user).execute
    end

    test "starts a new run and reports its id" do
      failed_step_run = create(:step_run, :failed, workflow_run: @run, step: @step)

      result = nil
      assert_difference("WorkflowRun.count", 1) do
        result = execute
      end

      assert_equal 0, result[:exit_code]
      payload = JSON.parse(result[:stdout])
      new_run = WorkflowRun.order(:created_at).last
      assert_equal new_run.id, payload["run_id"]
      assert_not_equal @run.id, payload["run_id"]
      assert_nil payload["retried_step_run_id"]
      assert_equal "failed", @run.reload.state
      assert_equal "failed", failed_step_run.reload.state
    end

    test "refuses a run that is still going" do
      run = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user)
      create(:step_run, :failed, workflow_run: run, step: @step)

      result = nil
      assert_no_difference([ "WorkflowRun.count", "StepRun.count" ]) do
        result = execute(run_id: run.id)
      end

      assert_not_equal 0, result[:exit_code]
      assert_includes result[:stderr], "Only a failed run can be retried."
    end
  end
end
