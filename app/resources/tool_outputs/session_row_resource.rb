# frozen_string_literal: true

module ToolOutputs
  # One row of list_sessions; params[:viewer_id] is the caller, for `mine`. `metadata` is not
  # returned wholesale: it carries prompts and context blobs, and only the workflow linkage helps
  # find a run.
  class SessionRowResource < BaseResource
    typelize_from TerminalSession

    attributes :id, :state, :queued_at

    typelize "string | null"
    attribute(:wait_reason) { |session| session.session_admission&.wait_reason }

    attributes :session_type, :agent_type, :models, :mode

    typelize :boolean
    attribute(:mine) { |session| session.user_id == params[:viewer_id] }

    typelize "number | null"
    attribute(:owner_id, &:user_id)

    typelize "string | null"
    attribute(:owner) { |session| session.user&.email }

    attributes :project_id

    typelize "number | null"
    attribute(:workflow_run_id) { |session| metadata(session)["workflow_run_id"] }

    typelize "number | null"
    attribute(:step_run_id) { |session| metadata(session)["step_run_id"] }

    typelize "string | null"
    attribute(:step_name) { |session| metadata(session)["step_name"] }

    attributes :created_at, :started_at, :ready_at, :finished_at, :error_message,
               :total_tokens, :input_tokens, :output_tokens, :cache_read_tokens, :cache_write_tokens, :cost_cents

    private

    def metadata(session) = session.metadata || {}
  end
end
