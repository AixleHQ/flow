# frozen_string_literal: true

module RunnerGateway
  module V1
    # `GET /runner/v1/ops?after=<seq>&wait=<s>` (docs/design/agent-runtimes/DESIGN.md
    # §6.2, §6.7): the long-poll a runner takes its environment's ops from.
    # `after` is the runner's acknowledgement, so ops at or below it are not
    # returned again. With nothing to return the request waits up to `wait`
    # seconds (default and maximum 25) and answers the moment an op is
    # enqueued; an empty 200 after the wait is the heartbeat.
    #
    # The access checks run again once the wait is over, before anything is
    # serialized: a credential revoked, an environment gone or the flag turned
    # off while the poll waited gets the refusal, not the payload. The ops the
    # poll selected stay deliverable until `after` acknowledges them, so
    # refusing then loses none.
    #
    # An answer without ops may carry `update` (§14.4, PROTOCOL.md §5.4): the
    # version the platform recommends and its pinned digest, offered only while the machine holds no session and runs below
    # it, and never to a runner or a machine that opted out
    # (Runners::Infrastructure::Gateway::Release.update_for). It is decided after the wait, from the
    # machine as it is then.
    #
    # The parameters are checked against
    # runner/protocol/schemas/v1/ops.query.json, whose `after` is at most
    # 2^63 - 1: runner_operations.sequence is a bigint, so a larger one cannot
    # be bound to the query.
    class OperationsController < ApplicationController
      before_action { authenticate(:access) }

      def index
        query = request.query_parameters.slice("after", "wait").transform_values { |value| decimal(value) }
        unless Runners::Infrastructure::Gateway::ProtocolSchema.valid?("ops.query", query)
          return refuse(:bad_request, "invalid_request",
                        "`after` and `wait` must be non-negative integers, and `after` at most 9223372036854775807.")
        end

        after = query.fetch("after", 0)
        wait = query.fetch("wait", Runners::Infrastructure::Operations::Queue::MAX_WAIT)

        operations = Runners::Infrastructure::Operations::Queue.poll(@credential.runner_environment, after: after, wait: wait)
        if wait.positive?
          reauthenticate
          return if performed?
        end

        response.set_header("Cache-Control", "no-store")
        answer = { ops: operations.map { |operation| RunnerGatewayOperationResource.new(operation).to_h } }
        offer = update_offer if operations.empty?
        answer[:update] = offer if offer
        render json: answer
      end

      private

      # The machine is read again, and only when the platform recommends a
      # newer version than the request's: a session may have taken it during
      # the wait.
      def update_offer
        return nil unless Runners::Infrastructure::Gateway::Release.below_recommended?(runner_version)

        environment = ActiveRecord::Base.uncached { RunnerEnvironment.find(@credential.runner_environment_id) }
        offer = Runners::Infrastructure::Gateway::Release.update_for(environment, runner_version: runner_version)
        return nil if offer.nil?

        RunnerGatewayUpdateResource.new(offer).to_h
      end

      # The before_action's checks, read fresh: this request's query cache, its
      # memoized flag values and the request-local copy of Rails.cache still
      # hold the answers from before the wait.
      def reauthenticate
        Current.feature_snapshot = nil
        Rails.cache.with_local_cache { ActiveRecord::Base.uncached { authenticate(:access) } }
      end

      # A query parameter written as a base-10 integer, as that integer; any
      # other value as it came, for the schema to refuse.
      def decimal(value)
        (Integer(value, 10, exception: false) if value.is_a?(String)) || value
      end
    end
  end
end
