# frozen_string_literal: true

require "test_helper"

module Activities
  module Workflow
    class MissingRecordTest < ActiveSupport::TestCase
      MISSING = 0

      INPUTS = {
        CheckSkipActivity => { "workflow_run_id" => MISSING, "step_id" => MISSING },
        CompleteStepActivity => { "step_run_id" => MISSING },
        CreateStepRunActivity => { "workflow_run_id" => MISSING, "step_id" => MISSING, "force_new" => true },
        FetchModeActivity => { "workflow_run_id" => MISSING },
        LaunchStepSessionActivity => { "step_run_id" => MISSING },
        MarkStepSkippedActivity => { "step_run_id" => MISSING, "reason" => "Skipped" },
        MoveToNextRuntimeActivity => { "workflow_run_id" => MISSING, "step_run_id" => MISSING },
        PrepareStepActivity => { "step_run_id" => MISSING },
        PrepareStepListActivity => { "workflow_run_id" => MISSING },
        ReassignRunOwnerActivity => { "workflow_run_id" => MISSING, "step_run_id" => MISSING },
        UpdateWorkflowRunStatusActivity => { "workflow_run_id" => MISSING, "status" => "running" }
      }.freeze

      INPUTS.each do |activity, input|
        test "#{activity.name.demodulize} fails without retrying when its record is gone" do
          error = assert_raises(Temporalio::Error::ApplicationError) { run_activity(activity, input) }

          assert error.non_retryable
          assert_equal "ActiveRecord::RecordNotFound", error.type
        end
      end
    end
  end
end
