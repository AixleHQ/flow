# frozen_string_literal: true

module Pages
  # What a page agent's session is built from (docs/design/interactive-pages.md
  # §6.5): the agent, instructions, skills, tools, connectors, repositories, config
  # items and assets of the workflow step the page refers to, read at every start.
  # A page agent never opens a review nor turns chat on; it gets `review_complete` by
  # injection, to close its page's review when someone in the chat says so.
  class AgentSetup
    EXCLUDED_TOOLS = %w[request_review page_chat_enable].freeze

    Result = Data.define(:runtime, :configured_agent, :model, :reasoning_effort, :params, :instructions)

    def self.for(page)
      new(page).call
    end

    def initialize(page)
      @page = page
      @step = page.setup_step
    end

    def call
      raise ArgumentError, "The page names no step to take its agent's setup from" unless @step

      probe = TerminalSession.new(user: @page.owner, project: @page.project, company: @page.project.company,
                                  session_type: "agent_session")
      config = StepSetupResolver.new(probe, @step).resolve
      runtime = config[:agent_runtime].to_s
      Result.new(
        runtime: runtime,
        configured_agent: @step.agent,
        model: @step.preferred_model.presence,
        reasoning_effort: @step.reasoning_effort.presence,
        instructions: instructions,
        params: {
          tool_ids: config[:tool_ids] - excluded_tool_ids,
          skill_ids: config[:skill_ids],
          mcp_server_ids: config[:mcp_server_ids],
          repository_ids: config[:repository_ids],
          input_asset_ids: config[:input_asset_ids],
          config_item_ids: config[:config_item_ids],
          integration_ids: config[:integration_ids],
          tracker_ids: config[:tracker_ids],
          page_inputs: config[:page_inputs].to_h.merge(@page.id => "edit")
        }
      )
    end

    private

    def excluded_tool_ids
      Tool.code_source.where(name: EXCLUDED_TOOLS).pluck(:id)
    end

    def instructions
      raw = @step.instructions.to_s
      return "" if raw.blank?

      InstructionReferences::Renderer.new(step: @step, project: @page.project).render(raw)
    end
  end
end
