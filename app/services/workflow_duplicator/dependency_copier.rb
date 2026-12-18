# frozen_string_literal: true

class WorkflowDuplicator
  # Deep-copies a workflow's dependency resources (agents, skills, MCP servers,
  # custom tools) into a target Project as project-local, independently-editable
  # rows, and remaps the source IDs to the new project-local IDs. See #302.
  #
  # Boundaries / product decisions (see design doc §3–§5):
  # - Never copies ConfigItem rows (the sole secrets boundary). MCP env/headers
  #   are copied VERBATIM — config_item:NAME references carry no secret material.
  # - Platform/System resources (System agents, platform tools, internal MCP
  #   servers) are passed through by ID — they are project-agnostic.
  # - Managed MCP servers are never deep-copied: passed through if still visible
  #   in the target project, otherwise the reference is dropped.
  # - Assets / repositories / integrations are intentionally NOT copied.
  # - Idempotent by (scope, name): a same-named project-local row is reused.
  #
  # After copying, #summary reports what was skipped / needs manual setup so the
  # UI can show a "needs setup" notice.
  class DependencyCopier
    # config_item:NAME references live inside MCP env/headers values.
    CONFIG_ITEM_REF = /config_item:(\w+)/

    def initialize(source:, target_project:, actor: Versions::Actor.system)
      @source = source
      @project = target_project
      @actor = actor
      @not_copied = {
        config_items: [],   # config_item:NAME refs the workflow relies on
        aws_oidc_roles: [], # names of the source project's AWS roles the copy dropped
        google_roles: [],   # names of the source project's Google roles the copy dropped
        azure_roles: [],    # names of the source project's Azure roles the copy dropped
        gated_tools: [],    # copied tools hidden until an integration is connected
        assets: false,      # assets intentionally not copied
        repositories: false, # repositories intentionally not copied
        integrations: false  # integrations intentionally not copied
      }
    end

    # ---- Mappers (return values are written straight into step columns /
    # workflow config). Array mappers ALWAYS return an array (never nil): the
    # steps JSONB columns are NOT NULL. agent_id is nullable, so nil is fine.

    def map_agent_id(id)
      return id if id.nil? || @project.nil?

      agent_map.fetch(id) { agent_map[id] = copy_agent(id) }
    end

    def map_skill_ids(ids)
      map_ids(ids) { |id| skill_map.fetch(id) { skill_map[id] = copy_skill(id) } }
    end

    def map_tool_ids(ids)
      map_ids(ids) { |id| tool_map.fetch(id) { tool_map[id] = copy_tool(id) } }
    end

    def map_mcp_server_ids(ids)
      map_ids(ids) { |id| mcp_map.fetch(id) { mcp_map[id] = copy_mcp_server(id) } }
    end

    # A tool limit follows its server onto the copy: a copy without it would be a
    # step that may call every tool.
    def map_mcp_tool_limits(limits)
      limits = MCP::ToolLimit.normalize_map(limits).compact
      return limits if @project.nil?

      limits.each_with_object({}) do |(id, tools), mapped|
        copy = mcp_map.fetch(id) { mcp_map[id] = copy_mcp_server(id) }
        mapped[copy] = tools if copy
      end
    end

    # Config items are the secrets boundary: the ROW is never copied, so the id
    # cannot be carried either — it would point the copy at another project's
    # vault. Resolve by NAME in the target project instead: an item the target
    # already has keeps working, and anything missing is reported in #summary so
    # the person finishing the setup knows exactly what to create.
    def map_config_item_ids(ids)
      map_ids(ids) { |id| resolve_config_item_by_name(id) }
    end

    # An AWS role is production access to one customer account, granted to one
    # project's integration, so it stays only on a copy inside that project. It is
    # never matched by name elsewhere: a same-named role in another project can
    # point at another account.
    def map_aws_oidc_role_ids(ids)
      return [] if ids.blank?
      return ids if within_source_project?

      if @source.scope_type == "Project"
        @not_copied[:aws_oidc_roles].concat(AwsOidcRole.for_project(@source.scope).where(id: ids).pluck(:name))
      end
      []
    end

    # As AWS roles: a role names one customer's service account, never matched by name.
    def map_google_role_ids(ids)
      return [] if ids.blank?
      return ids if within_source_project?

      if @source.scope_type == "Project"
        @not_copied[:google_roles].concat(GoogleRole.for_project(@source.scope).where(id: ids).pluck(:name))
      end
      []
    end

    # As AWS roles: a role names one customer's Entra identity, never matched by name.
    def map_azure_role_ids(ids)
      return [] if ids.blank?
      return ids if within_source_project?

      if @source.scope_type == "Project"
        @not_copied[:azure_roles].concat(AzureRole.for_project(@source.scope).where(id: ids).pluck(:name))
      end
      []
    end

    # An attached integration is access to one account of one project's company, so, like an
    # AWS role, it stays only on a copy inside the same project. Another project attaches its own.
    def map_integration_ids(ids)
      return [] if ids.blank?
      return ids if within_source_project?

      []
    end

    # A tracker is one external project of one project's connection: it stays only on a copy inside
    # the same project (docs/design/session-trackers.md §5.1). Another project attaches its own.
    def map_tracker_ids(ids)
      return [] if ids.blank?
      return ids if within_source_project?

      []
    end

    # Human-readable summary of what was NOT copied / needs setup. Returns nil
    # when nothing needs attention, so callers can conditionally surface it.
    def summary
      note_intentional_skips
      messages = []

      if @not_copied[:config_items].any?
        names = @not_copied[:config_items].uniq.sort.join(", ")
        messages << "Secrets/config are not copied — add these config items in the project: #{names}."
      end

      if @not_copied[:aws_oidc_roles].any?
        names = @not_copied[:aws_oidc_roles].uniq.sort.join(", ")
        messages << "AWS roles are not copied — attach this project's AWS roles where the copy needs them: #{names}."
      end

      if @not_copied[:google_roles].any?
        names = @not_copied[:google_roles].uniq.sort.join(", ")
        messages << "Google roles are not copied — attach this project's Google roles where the copy needs them: " \
                    "#{names}."
      end

      if @not_copied[:azure_roles].any?
        names = @not_copied[:azure_roles].uniq.sort.join(", ")
        messages << "Azure roles are not copied — attach this project's Azure roles where the copy needs them: " \
                    "#{names}."
      end

      if @not_copied[:gated_tools].any?
        names = @not_copied[:gated_tools].uniq.sort.join(", ")
        messages << "Some tools require an integration before they are usable: #{names}."
      end

      messages << "Secrets, assets, repositories and integrations are not copied — add/connect them in the project as needed."

      { needs_setup: messages }
    end

    private

    # nil-safe, always-array id mapper. Uses filter_map so pass-through and
    # copied ids both land in an Array, satisfying the NOT NULL jsonb columns.
    def map_ids(ids)
      return ids || [] if @project.nil? || ids.blank?

      ids.filter_map { |id| yield(id) }
    end

    def agent_map = @agent_map ||= {}
    def skill_map = @skill_map ||= {}
    def tool_map  = @tool_map ||= {}
    def mcp_map   = @mcp_map ||= {}

    # ---- Agent -------------------------------------------------------------

    def copy_agent(id)
      agent = source_owned(Agent).find_by(id: id)
      return nil unless agent                                 # unknown or another tenant's → dropped
      return id if project_local?(agent)                      # already target-local

      existing = @project.agents.unarchived.find_by(name: agent.name) # name unique per scope → reuse
      return existing.id if existing

      created(@project.agents.new(
        name: agent.name, title: agent.title, icon: agent.icon,
        persona: agent.persona, communication_style: agent.communication_style,
        principles: agent.principles, source: agent.source
      )).id
    end

    # ---- Skill -------------------------------------------------------------

    def copy_skill(id)
      skill = source_owned(Skill).find_by(id: id)
      return nil unless skill
      return id if project_local?(skill)

      existing = Skill.for_project(@project).unarchived.find_by(name: skill.name)
      return existing.id if existing

      created(Skill.new(
        scope: @project, origin: skill.origin,
        name: skill.name, title: skill.title, description: skill.description,
        package: skill.package, source: skill.source, source_url: skill.source_url,
        content: skill.content, content_hash: skill.content_hash, files: skill.files, install_count: 0
      )).id
    end

    # ---- MCPServer ---------------------------------------------------------

    def copy_mcp_server(id)
      server = source_owned(MCPServer).find_by(id: id)
      return nil unless server
      return id if server.internal?                           # internal → shared, pass through
      return id if project_local?(server)

      collect_config_item_refs(server.env)
      collect_config_item_refs(server.headers)

      existing = MCPServer.for_project(@project).unarchived.find_by(name: server.name)
      return existing.id if existing

      created(MCPServer.new(
        scope: @project,
        name: server.name,
        url: server.url, transport: server.transport, description: server.description,
        command: server.command, args: server.args, enabled: server.enabled,
        env: server.env, headers: server.headers # verbatim — secrets live in ConfigItem, not here (D3)
      )).id
    end

    # ---- Tool --------------------------------------------------------------

    def copy_tool(id)
      tool = source_owned(Tool).find_by(id: id)
      return nil unless tool
      return id if tool.platform_tool?                        # system/internal/workflow/meta → shared
      return id if tool.deleted?                              # skip soft-deleted source tools
      return id if project_local?(tool)

      collect_config_item_names(tool.required_config_items)
      @not_copied[:gated_tools] << tool.picker_name if tool.requires_integration.present?

      existing = Tool.for_project(@project).find_by(name: tool.name)
      return existing.id if existing

      new_tool = Tool.new(
        scope: @project,
        name: tool.name, display_name: tool.display_name, description: tool.description,
        docker_image: tool.docker_image, command: tool.command,
        execution_mode: tool.execution_mode, input_schema: tool.input_schema,
        required_config_items: tool.required_config_items, enabled: tool.enabled,
        requires_integration: tool.requires_integration # D9 — kept; tool stays gated until integration connected
      )

      Versions.save!(new_tool, actor: @actor) do
        new_tool.save!
        copy_tool_files(tool, new_tool)
      end
      new_tool.id
    end

    # Replicates tool_files, including binary Shrine attachments, not just the
    # legacy text `content` column (§4 Tool / D6). A binary file is copied to an
    # object of its own: sharing the source's stored file would let deleting either
    # tool delete the other's bytes — across projects, since the catalog copies
    # between them.
    def copy_tool_files(source_tool, new_tool)
      source_tool.tool_files.each do |tf|
        copy = new_tool.tool_files.build(path: tf.path, content: tf.content)
        copy.file_attacher.attach(tf.file) if tf.file.present?
        copy.save!
      end
    end

    def created(record)
      Versions.save!(record, actor: @actor) { record.save! }
      record
    end

    # ---- ConfigItem --------------------------------------------------------

    # Never creates anything: an id that has no same-named item in the target
    # project is dropped from the copy and named in the summary.
    def resolve_config_item_by_name(id)
      source_item = source_owned(ConfigItem).find_by(id: id)
      return nil if source_item.nil?
      return source_item.id if project_local?(source_item)

      match = ConfigItem.for_project(@project).find_by(name: source_item.name)
      return match.id if match

      @not_copied[:config_items] << source_item.name
      nil
    end

    # ---- Config-item / summary helpers ------------------------------------

    def collect_config_item_refs(jsonb)
      return if jsonb.blank?

      jsonb.each_value do |value|
        next unless value.is_a?(String)

        value.scan(CONFIG_ITEM_REF).each { |(name)| @not_copied[:config_items] << name }
      end
    end

    def collect_config_item_names(names)
      return if names.blank?

      Array(names).each { |name| @not_copied[:config_items] << name.to_s.upcase }
    end

    # Only what the SOURCE workflow's tenant owns is copied: a step's id lists
    # are written by users and agents, so an id there can name another
    # company's row — which a copy would otherwise clone, headers and all.
    def source_owned(klass)
      source_project = @source.scope if @source.respond_to?(:scope_type) && @source.scope_type == "Project"
      TenantScope.owned(klass, project: source_project)
    end

    def within_source_project?
      @project.present? && @source.scope_type == "Project" && @source.scope_id == @project.id
    end

    def project_local?(resource)
      resource.scope_type == "Project" && resource.scope_id == @project.id
    end

    def note_intentional_skips
      @not_copied[:assets] = true
      @not_copied[:repositories] = true
      @not_copied[:integrations] = true
    end
  end
end
