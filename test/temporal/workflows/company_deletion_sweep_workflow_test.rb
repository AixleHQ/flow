# frozen_string_literal: true

require "test_helper"

module Workflows
  class CompanyDeletionSweepWorkflowTest < ActiveSupport::TestCase
    TASK_QUEUE = "company-deletion-sweep-test"
    CALLS = Concurrent::Array.new

    class FakeMarkActivity < Temporalio::Activity::Definition
      activity_name "tenants_mark_abandoned_trials_activity"
      def execute(_input = nil)
        CALLS << :mark
        { "marked" => 0, "would_mark" => 2 }
      end
    end

    class FakePurgeActivity < Temporalio::Activity::Definition
      activity_name "tenants_purge_pending_deletion_activity"
      def execute(_input = nil)
        CALLS << :purge
        { "purged" => 1, "held" => 0 }
      end
    end

    setup do
      CALLS.clear
      proxy = Object.new
      %w[tenants_mark_abandoned_trials_activity tenants_purge_pending_deletion_activity].each do |name|
        proxy.define_singleton_method(name) { TemporalWorkflowHelper::ActivityRef.new(name, TASK_QUEUE) }
      end
      CompanyDeletionSweepWorkflow.stubs(:_preloaded_activities).returns(proxy)
    end

    test "marks the abandoned trials before it deletes the companies whose time is up" do
      result = run_workflow(CompanyDeletionSweepWorkflow,
                            activities: [ FakeMarkActivity.new, FakePurgeActivity.new ], task_queue: TASK_QUEUE)

      assert_equal %i[mark purge], CALLS
      assert_equal({ "marked" => 0, "would_mark" => 2 }, result["marked"])
      assert_equal({ "purged" => 1, "held" => 0 }, result["purged"])
    end
  end
end
