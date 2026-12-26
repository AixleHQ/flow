# frozen_string_literal: true

module Activities
  module Workflow
    # A step that pins no runtime stopped on its owner's quota or login: move it to
    # the next runtime in the owner's order, if one can start (Agents::NextRuntime).
    class MoveToNextRuntimeActivity < ::Activities::Base
      def run(input)
        workflow_run = WorkflowRun.find(input.workflow_run_id)
        step_run = workflow_run.step_runs.find_by(id: input.step_run_id)
        { "moved" => Agents::NextRuntime.move!(workflow_run, step_run: step_run) }
      end
    end
  end
end
