# frozen_string_literal: true

require "test_helper"

module Agents
  class NextRuntimeTest < ActiveSupport::TestCase
    setup do
      @owner = create(:user, :with_company, name: "Anna")
      @company = @owner.companies.first
      @project = create(:project, company: @company, owner: @owner)
      @workflow = create(:workflow, scope: @project)
      @step = create(:step, workflow: @workflow)
      %w[claude_code cursor_cli].each do |runtime|
        create(:agent_credential, user: @owner, company: @company, agent_type: runtime)
      end
      @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @owner, agent_runtime: nil)
    end

    def stopped_step_run(runtime, category = "quota_exceeded", user: @owner)
      session = create(:terminal_session, :agent_session, user: user, project: @project, agent_type: runtime,
                                                          session_type: "workflow_step", state: "failed")
      create(:step_run, workflow_run: @run, step: @step, state: "failed", error_message: "Out of credits",
                        error_category: category, terminal_session: session)
    end

    test "a step that stopped on its owner's first runtime moves to the next, and says so" do
      step_run = stopped_step_run("claude_code")
      @run.mark_quota_failed!(credential_id: AgentCredential.find_by!(user: @owner, agent_type: "claude_code").id)

      assert NextRuntime.move!(@run, step_run: step_run)

      assert_equal "Out of credits\n\nClaude Code stopped: its quota ran out. " \
                   "Running again on Cursor CLI, next in Anna's runtime order.", step_run.reload.error_message
      assert_nil @run.reload.failure_reason, "the stop no longer says why the run ends"
      assert_nil @run.failed_agent_credential_id
    end

    test "passes over a runtime that cannot start for the one after it" do
      create(:agent_credential, user: @owner, company: @company, agent_type: "codex",
                                quota_exhausted_until: 1.hour.from_now)
      @owner.company_memberships.find_by!(company: @company).update!(runtime_order: %w[claude_code codex cursor_cli])
      step_run = stopped_step_run("claude_code", "auth_expired")

      assert NextRuntime.move!(@run, step_run: step_run)
      assert_match(/Claude Code stopped: its login failed\. Running again on Cursor CLI/, step_run.reload.error_message)
    end

    test "never moves a step back to a runtime this run stopped on" do
      stopped_step_run("claude_code", "auth_expired")
      step_run = stopped_step_run("cursor_cli", "auth_expired")

      assert_not NextRuntime.move!(@run, step_run: step_run)
      assert_equal "Out of credits", step_run.reload.error_message
    end

    test "a runtime a previous owner of the run stopped on is still open to the new owner" do
      previous = create(:user, company: @company)
      stopped_step_run("cursor_cli", user: previous)

      assert_equal [], @run.runtimes_stopped_on
      assert NextRuntime.move!(@run, step_run: stopped_step_run("claude_code"))
    end

    test "a step that pins a runtime, or a run started on a chosen one, stays where it is" do
      step_run = stopped_step_run("claude_code")
      @step.update!(required_agent_runtime: "claude_code")

      assert_not NextRuntime.move!(@run, step_run: step_run)

      @step.update!(required_agent_runtime: nil)
      @run.update!(agent_runtime: "claude_code")

      assert_not NextRuntime.move!(@run, step_run: step_run)
    end

    test "the workflow's activity reports whether the step moved" do
      step_run = stopped_step_run("claude_code")

      result = run_activity(Activities::Workflow::MoveToNextRuntimeActivity,
                            { "workflow_run_id" => @run.id, "step_run_id" => step_run.id })

      assert_equal({ "moved" => true }, result)
    end
  end
end
