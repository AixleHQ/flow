# frozen_string_literal: true

module InternalTools
  class Base
    extend Tools::DefinitionDSL
    include Tools::TaskLookup

    # Required parameters the tool answers for itself when left out, with a
    # message that tells the agent what to send instead of the generic one.
    class_attribute :answers_missing, default: [].freeze

    BOARD_PARAM = "Board key (e.g. DEV) from the Boards list in your instructions. Optional: leave it out to " \
                  "work on the whole project."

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

    def board_resolver(project)
      Boards::Resolver.new(project, tool: self.class.name.demodulize.underscore, caller_id: session&.id)
    end

    # The board the call names in `board`, nil when it names none.
    def named_board(project)
      board_resolver(project).find(params[:board])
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
