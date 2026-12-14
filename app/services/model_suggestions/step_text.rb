# frozen_string_literal: true

module ModelSuggestions
  # One step as the classifier reads it: about what its agent is told, in the layout the rule was
  # measured with (docs/design/workflow-model-recommendations.md §3.2). Built from the builder's
  # unsaved payload, so the window rates what the editor shows. It names tools, skills, servers and
  # config items; it never carries a config item's value, a secret or repository content.
  class StepText
    LIMIT = 60_000
    PERSONA_LIMIT = 1_500
    LINE_LIMIT = 300

    # @param payload [Hash] the builder's aggregate payload (AggregatesController.permitted)
    def initialize(workflow:, project:, payload:)
      @workflow = workflow
      @project = project
      @payload = payload.to_h.deep_stringify_keys
      config = workflow.linked_config.merge(@payload["config"].to_h)
      @base = { tools: ids(config["base_tool_ids"]), skills: ids(config["base_skill_ids"]),
                mcp: ids(config["base_mcp_server_ids"]) }
    end

    def steps = Array(@payload["steps"])

    def for(step)
      parts = [
        "# Workflow: #{@payload['name']}", @payload["description"].to_s.strip,
        "## Step: #{step['name']}", *agent_lines(step["agent_id"]),
        "## Instructions", render(step["instructions"].to_s).strip,
        *sub_step_lines(step["sub_steps"]),
        *section("Tools", tools.values_at(*(ids(step["tool_ids"]) | @base[:tools])).compact.map { |t| line(t.name, t.description) }),
        *section("Skills", skills.values_at(*(ids(step["skill_ids"]) | @base[:skills])).compact.map { |s| line(s.name, s.description) }),
        *section("MCP servers", servers.values_at(*(ids(step["mcp_server_ids"]) | @base[:mcp])).compact.map { |m| line(m.name, m.description) }),
        *section("Expected outputs", [ Array(step["output_asset_specs"]).filter_map { |spec| spec["name"].presence }.join(", ") ])
      ]
      parts.compact_blank.join("\n\n").first(LIMIT)
    end

    private

    def ids(list) = Array(list).compact_blank.map(&:to_i)

    def agent_lines(agent_id)
      agent = agent_id.presence && agents[agent_id.to_i]
      return [] unless agent

      [ "Agent: #{agent.title.presence || agent.name}", agent.persona.to_s.strip.first(PERSONA_LIMIT) ]
    end

    def sub_step_lines(sub_steps)
      lines = Array(sub_steps).filter_map do |sub|
        next if sub["name"].blank? && sub["instructions"].blank?

        [ "- #{sub['name']}", sub["instructions"].to_s.strip.presence ].compact.join(": ")
      end
      section("Steps", [ lines.join("\n") ])
    end

    def section(title, lines)
      lines = lines.compact_blank
      lines.empty? ? [] : [ "## #{title}", lines.join("\n") ]
    end

    def line(name, description) = "- #{[ name, description.to_s.squish.presence ].compact.join(': ')}".first(LINE_LIMIT)

    # A reference to a step, an output or a resource reads as its name, as at launch.
    def render(text) = InstructionReferences::Renderer.new(step: Step.new(workflow: @workflow), project: @project).render(text)

    def agents = @agents ||= Agent.visible_for_project(@project).where(id: steps.filter_map { |s| s["agent_id"].presence&.to_i }).index_by(&:id)

    def tools = @tools ||= Tool.visible_for_project(@project).where(id: all_ids("tool_ids", :tools)).index_by(&:id)

    def skills = @skills ||= Skill.visible_for_project(@project).where(id: all_ids("skill_ids", :skills)).index_by(&:id)

    def servers = @servers ||= MCPServer.visible_for_project(@project).where(id: all_ids("mcp_server_ids", :mcp)).index_by(&:id)

    def all_ids(column, base) = steps.flat_map { |s| ids(s[column]) } | @base[base]
  end
end
