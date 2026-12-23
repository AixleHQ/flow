# frozen_string_literal: true

require "test_helper"

module Workflows
  class TerminalAuthReconciliationWorkflowTest < ActiveSupport::TestCase
    TASK_QUEUE = "terminal-auth-reconciliation-test"

    class FakeReconcileActivity < Temporalio::Activity::Definition
      activity_name "container_reconcile_terminal_auth_activity"
      def execute(_input = nil)
        { checked: 5, repaired: 2, failed: 0 }
      end
    end

    class FlakyReconcileActivity < Temporalio::Activity::Definition
      activity_name "container_reconcile_terminal_auth_activity"
      @attempts = 0
      class << self
        attr_accessor :attempts
      end
      def execute(_input = nil)
        self.class.attempts += 1
        raise "transient failure" if self.class.attempts < 2

        { checked: 0, repaired: 0, failed: 0 }
      end
    end

    setup do
      proxy = Object.new
      proxy.define_singleton_method(:container_reconcile_terminal_auth_activity) do
        TemporalWorkflowHelper::ActivityRef.new("container_reconcile_terminal_auth_activity", TASK_QUEUE)
      end
      TerminalAuthReconciliationWorkflow.stubs(:_preloaded_activities).returns(proxy)
    end

    test "executes the reconcile activity and returns its counts" do
      result = run_workflow(TerminalAuthReconciliationWorkflow,
                            activities: [ FakeReconcileActivity.new ], task_queue: TASK_QUEUE)

      assert_equal 5, result["checked"]
      assert_equal 2, result["repaired"]
    end

    test "retries a failed attempt once" do
      FlakyReconcileActivity.attempts = 0

      run_workflow(TerminalAuthReconciliationWorkflow,
                   activities: [ FlakyReconcileActivity.new ], task_queue: TASK_QUEUE)

      assert_equal 2, FlakyReconcileActivity.attempts
    end
  end
end
