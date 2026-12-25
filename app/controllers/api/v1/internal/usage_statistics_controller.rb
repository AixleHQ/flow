# frozen_string_literal: true

module Api
  module V1
    module Internal
      class UsageStatisticsController < Api::V1::Internal::ApplicationController
        # POST /api/v1/internal/usage_statistics
        def create
          result = UsageStatisticsService.process(request.raw_post)

          case result.status
          when :ok
            render json: { status: "ok" }
          when :accepted
            head :accepted
          when :bad_request
            render_json_error(:bad_request, "invalid_payload", result.error)
          when :not_found
            render_json_error(:not_found, "not_found", result.error)
          when :unauthorized
            render_json_error(:unauthorized, "unauthenticated", result.error)
          else
            render_json_error(:internal_server_error, "not_saved", result.error || "Failed to persist usage")
          end
        end
      end
    end
  end
end
