# frozen_string_literal: true

module Pages
  # What a page agent's session is built from (docs/design/interactive-pages.md
  # §6.5): the agent, instructions, skills, tools, connectors, repositories, config
  # items and assets of the workflow step the page refers to, read at every start.
  # A page that names no step gets a bare agent: the owner's first runtime that can
  # start, no instructions but the brief, and only the page's own tools, which come
  # by injection. A page agent never opens a review nor turns chat on; it gets
  # `review_complete` by injection, to close its page's review when someone in the
  # chat says so.
  class AgentSetup
    EXCLUDED_TOOLS = %w[request_review page_chat_enable].freeze

    Result = Data.define(:runtime, :configured_agent, :model, :reasoning_effort, :resources, :instructions,
                         :interface)

    def self.for(page)
      new(page).call
    end

    def initialize(page)
      @page = page
      @step = page.setup_step
    end

    def call
      @step ? from_step : bare
    end

    def instructions
      raw = @step&.instructions.to_s
      return "" if raw.blank?

      InstructionReferences::Renderer.new(step: @step, project: @page.project).render(raw)
    end

    private

    def from_step
      probe = TerminalSession.new(user: @page.owner, project: @page.project, company: @page.project.company,
                                  session_type: "agent_session")
      config = StepSetupResolver.new(probe, @step).resolve
      Result.new(
        runtime: @step.required_agent_runtime.presence || owner_runtime,
        configured_agent: @step.agent,
        model: @step.preferred_model.presence,
        reasoning_effort: @step.reasoning_effort.presence,
        interface: @step.interface,
        instructions: instructions,
        resources: {
          tool_ids: config[:tool_ids] - excluded_tool_ids,
          skill_ids: config[:skill_ids],
          mcp_server_ids: config[:mcp_server_ids],
          mcp_tool_limits: config[:mcp_tool_limits],
          repository_ids: config[:repository_ids],
          input_asset_ids: config[:input_asset_ids],
          config_item_ids: config[:config_item_ids],
          integration_ids: config[:integration_ids],
          tracker_ids: config[:tracker_ids],
          page_inputs: config[:page_inputs].to_h.merge(@page.id => "edit")
        }
      )
    end

    def bare
      Result.new(
        runtime: owner_runtime, configured_agent: nil, model: nil, reasoning_effort: nil, interface: nil, instructions: "",
        resources: {
          tool_ids: [], skill_ids: [], mcp_server_ids: [], repository_ids: [], input_asset_ids: [],
          config_item_ids: [], integration_ids: [], tracker_ids: [], page_inputs: { @page.id => "edit" }
        }
      )
    end

    # The same pick a workflow step that pins no runtime makes (SessionService#workflow_step_runtime).
    def owner_runtime
      Agents::RuntimeOrder.runtime_for(user_id: @page.owner_id, company_id: @page.project.company_id) || "claude_code"
    end

    def excluded_tool_ids
      Tool.code_source.where(name: EXCLUDED_TOOLS).pluck(:id)
    end
  end
end
