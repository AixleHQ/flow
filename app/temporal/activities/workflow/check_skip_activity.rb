# frozen_string_literal: true

module Activities
  module Workflow
    class CheckSkipActivity < ::Activities::Base
      def run(input)
        workflow_run = WorkflowRun.find(input.workflow_run_id)
        step = Step.find(input.step_id)
        evaluator = StepSkipEvaluator.new(step, workflow_run)

        {
          "should_skip" => evaluator.should_skip?,
          "reason" => evaluator.skip_reason
        }
      end
    end
  end
end
