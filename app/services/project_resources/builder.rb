# frozen_string_literal: true

module ProjectResources
  # Creates project-scoped agents, skills, tools and MCP servers from plain
  # attribute hashes, with an explicit allow-list of what each carries. Used by
  # Templates::Installer, which reads the attributes out of a template package.
  class Builder
    AGENT_ATTRIBUTES = %i[name title icon persona communication_style principles source].freeze
    SKILL_ATTRIBUTES = %i[name title description package source source_url content content_hash files origin].freeze
    TOOL_ATTRIBUTES = %i[name display_name description docker_image command execution_mode input_schema
                         required_config_items enabled requires_integration].freeze
    MCP_SERVER_ATTRIBUTES = %i[name url transport description command args enabled env headers auth_type
                               credential_scope connector_name connector_version connector_manifest].freeze

    # @param actor [Versions::Actor] who is creating them, for their version history
    def initialize(project, actor: Versions::Actor.system)
      @project = project
      @actor = actor
    end

    def agent!(attributes)
      created(@project.agents.new(attributes.to_h.symbolize_keys.slice(*AGENT_ATTRIBUTES)))
    end

    def skill!(attributes)
      created(Skill.new(attributes.to_h.symbolize_keys.slice(*SKILL_ATTRIBUTES).merge(scope: @project, install_count: 0)))
    end

    # @param files [Array<Hash>] `{ path:, content: }` for text files; add
    #   `file:` (an uploaded file or IO) for a binary one, stored as a new object
    #   of this tool's own.
    def tool!(attributes, files: [])
      tool = Tool.new(attributes.to_h.symbolize_keys.slice(*TOOL_ATTRIBUTES).merge(scope: @project))
      Versions.save!(tool, actor: @actor) do
        tool.save!
        files.each do |file|
          file = file.to_h.symbolize_keys
          copy = tool.tool_files.build(file.slice(:path, :content))
          copy.file_attacher.attach(file[:file]) if file[:file]
          copy.save!
        end
      end
      tool
    end

    def mcp_server!(attributes)
      created(MCPServer.new(attributes.to_h.symbolize_keys.slice(*MCP_SERVER_ATTRIBUTES).merge(scope: @project)))
    end

    # Rewriting a row in place, as one new version of it: a template update.
    def update_agent!(agent, attributes) = updated(agent, attributes, AGENT_ATTRIBUTES)
    def update_skill!(skill, attributes) = updated(skill, attributes, SKILL_ATTRIBUTES)
    def update_mcp_server!(server, attributes) = updated(server, attributes, MCP_SERVER_ATTRIBUTES)

    def update_tool!(tool, attributes, files: [])
      Versions.save!(tool, actor: @actor) do
        tool.update!(attributes.to_h.symbolize_keys.slice(*TOOL_ATTRIBUTES))
        tool.tool_files.destroy_all
        files.each { |file| tool.tool_files.create!(file.to_h.symbolize_keys.slice(:path, :content)) }
      end
      tool
    end

    private

    def updated(record, attributes, allowed)
      Versions.save!(record, actor: @actor) { record.update!(attributes.to_h.symbolize_keys.slice(*allowed)) }
      record
    end

    def created(record)
      Versions.save!(record, actor: @actor) { record.save! }
      record
    end
  end
end
