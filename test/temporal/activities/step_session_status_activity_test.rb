# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class StepSessionStatusActivityTest < ActiveSupport::TestCase
      setup do
        @company = create(:company)
        @user = create(:user, company: @company)
        @project = create(:project, company: @company, owner: @user)
        @workflow = create(:workflow, scope: @project)
        @run = create(:workflow_run, :running, project: @project, workflow: @workflow, user: @user)
      end

      test "a session cancelled by Skip is not reported as cancelled, any other cancelled session is" do
        skipped, running = %w[skipped running].map do |state|
          session = create(:terminal_session, user: @user, project: @project, session_type: "workflow_step",
                                              state: "cancelled")
          create(:step_run, workflow_run: @run, step: create(:step, workflow: @workflow), state: state,
                            terminal_session: session)
        end

        result = run_activity(StepSessionStatusActivity,
                              { "workflow_run_id" => @run.id, "step_run_ids" => [ skipped.id, running.id ] })

        assert_not result["cancelled"]
        assert_equal({ "state" => nil, "step_state" => "skipped" }, result["sessions"][skipped.id.to_s])
        assert_equal({ "state" => "cancelled", "step_state" => "running" }, result["sessions"][running.id.to_s])
      end
    end
  end
end
