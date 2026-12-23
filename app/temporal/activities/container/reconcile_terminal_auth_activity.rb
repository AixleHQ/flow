# frozen_string_literal: true

module Activities
  module Container
    class ReconcileTerminalAuthActivity < ::Activities::Base
      def run(_input = nil)
        summary = runtime.reconcile_terminal_auth_middlewares
        log(summary[:failed].positive? ? :warn : :info,
            "terminal-auth reconcile: #{summary.map { |key, value| "#{key}=#{value}" }.join(' ')}")
        summary
      end

      private

      def runtime
        @runtime ||= ContainerRuntime.build
      end
    end
  end
end
