# frozen_string_literal: true

module ToolOutputs
  # The container side of a step run. A step run that dies in seconds usually failed before it
  # ran anything, and the reason sits here: context_metadata carries bmad_install_status /
  # bmad_install_error.
  class StepRunSessionResource < BaseResource
    # A few kilobytes per call that only matter when the question is "why did
    # this step see (or not see) that resource".
    CONTEXT_DETAIL_KEYS = %w[sections config_resolution applied_builders skipped_builders].freeze

    typelize_from TerminalSession

    attributes :id, :state, :session_type, :agent_type, :started_at, :finished_at

    typelize "string | null"
    attribute(:error_message) { |session| StepRunResource.truncate(session.error_message) }

    typelize "Record<string, unknown> | null"
    attribute(:context_metadata) do |session|
      metadata = session.context_metadata
      next metadata if params[:include_context] == true || !metadata.is_a?(Hash)

      metadata.except(*CONTEXT_DETAIL_KEYS)
    end
  end
end
