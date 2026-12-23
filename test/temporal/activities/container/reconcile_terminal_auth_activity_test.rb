# frozen_string_literal: true

require "test_helper"

module Activities
  module Container
    class ReconcileTerminalAuthActivityTest < ActiveSupport::TestCase
      setup do
        @runtime = stub_container_runtime
      end

      teardown do
        cleanup_runtime_overrides
      end

      test "returns the runtime's counts" do
        @runtime.terminal_auth_reconciliation = { checked: 3, repaired: 1, failed: 1 }

        assert_equal({ checked: 3, repaired: 1, failed: 1 }, run_activity(ReconcileTerminalAuthActivity))
      end

      test "is a pass with nothing to do on a runtime without per-namespace middlewares" do
        assert_equal({ checked: 0, repaired: 0, failed: 0 }, run_activity(ReconcileTerminalAuthActivity))
      end
    end
  end
end
