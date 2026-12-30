# frozen_string_literal: true

module Activities
  module Session
    class ReconcileAdmissionsActivity < Base
      def run(_input = nil)
        SessionAdmissionReconciler.run
        WorkerQueueNotice.check
        { reconciled: true }
      end
    end
  end
end
