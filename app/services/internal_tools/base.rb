# frozen_string_literal: true

module InternalTools
  class Base
    extend Tools::DefinitionDSL
    include Tools::TaskLookup

    attr_reader :params, :session, :mcp_server

    def initialize(params:, session:, mcp_server: nil)
      @params = params.with_indifferent_access
      @session = session
      @mcp_server = mcp_server
    end

    def execute
      raise NotImplementedError, "#{self.class}#execute must be implemented"
    end

    private

    def project
      session&.project
    end

    def step_run
      session&.step_run
    end

    def workflow_run
      step_run&.workflow_run
    end

    def draft_test_run?
      workflow_run&.workflow&.draft? || false
    end

    # The session's one current user (design github-user-identity §2.4): set when
    # the session is created, never computed again. Tools that record who acted
    # read it here rather than deriving it from the card or the run.
    def session_user
      session&.user
    end

    # How the Inbox names the agent behind a change made through a tool.
    def agent_label
      session&.configured_agent&.name || session&.agent_type.to_s.titleize.presence || "Agent"
    end

    def require_workflow_context!
      raise WorkflowContextError, "This tool requires a workflow context (no step_run on session)" unless step_run
    end

    def success(text)
      { exit_code: 0, stdout: text.to_s, stderr: "" }
    end

    def error(text)
      { exit_code: 1, stdout: "", stderr: text.to_s }
    end
  end
end
