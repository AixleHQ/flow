# frozen_string_literal: true

module Runners
  module Infrastructure
    module Credentials
      # A refusal of the runner gateway's credential checks: the reason is the
      # protocol's error code, which the gateway maps to a status
      # (RunnerGateway::V1::ApplicationController::REFUSAL_STATUS).
      class Refused < StandardError
        attr_reader :reason

        def initialize(reason, message)
          @reason = reason
          super(message)
        end
      end
    end
  end
end
