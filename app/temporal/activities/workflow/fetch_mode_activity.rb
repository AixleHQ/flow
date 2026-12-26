# frozen_string_literal: true

module Activities
  module Workflow
    class FetchModeActivity < ::Activities::Base
      def run(input)
        workflow_run = WorkflowRun.find(input.workflow_run_id)
        { "mode" => workflow_run.mode.to_s }
      end
    end
  end
end
