# frozen_string_literal: true

module Templates
  # Everything a template must satisfy before it is mirrored or installed. The
  # JSON Schema covers shape; this adds what a schema cannot say: references
  # between sections resolve, the step graph is acyclic, snapshots match their
  # hashes, and no secret-shaped literal hides in an MCP header.
  #
  # Run by the catalog sync AND again by the installer — the mirror is not
  # trusted to have been validated (design §4.6).
  class Validator
    InvalidPackage = Class.new(StandardError) do
      attr_reader :errors

      def initialize(errors)
        @errors = errors
        super(errors.join("; "))
      end
    end

    # A header/env value must be a config item reference or an install input.
    # Literals are refused outright: the validator does not guess which strings
    # are secrets (design §6.2).
    # An auth-scheme prefix is allowed in front of the reference ("Bearer
    # config_item:TOKEN"): session start substitutes references anywhere in the
    # string, and the prefix is a fixed word, never a value.
    REFERENCE_VALUE = /\A((Bearer|Token|Basic) )?(config_item:[A-Z][A-Z0-9_]*|\{\{\s*inputs\.[a-z][a-z0-9_]*\s*\}\})\z/
    CONFIG_ITEM_REF = /config_item:([A-Z][A-Z0-9_]*)/
    # A column named in quotes after on_pass / on_fail, as step instructions pass it to
    # request_review or board_create_gate.
    GATE_ROUTE = /\b(on_pass|on_fail)\W{0,3}["'`“]([^"'`”\n]{1,80})["'`”]/

    Route = Data.define(:workflow, :step, :param, :column)

    # Every column a step's instructions (or its sub-steps') route a gate to.
    def self.gate_routes(package)
      package.section("workflows").flat_map do |workflow|
        workflow["steps"].flat_map do |step|
          texts = [ step["instructions"] ] + Array(step["sub_steps"]).pluck("instructions")
          texts.join("\n").scan(GATE_ROUTE).uniq.map do |param, column|
            Route.new(workflow: workflow["key"], step: step["key"], param: param, column: column.strip)
          end
        end
      end
    end

    def initialize(package)
      @package = package
      @definition = package.definition
      @errors = []
    end

    def self.validate!(package)
      errors = new(package).errors
      raise InvalidPackage, errors if errors.any?

      package
    end

    def errors
      @errors = schema_errors
      # Semantic checks assume the shape the schema guarantees.
      return @errors if @errors.any?

      @errors << "the template installs nothing — add at least one agent, skill, server, tool, file, variable, board or workflow" if @package.empty?
      check_unique_keys
      check_boards
      check_step_references
      check_tool_limit_transports
      check_depends_on
      check_reasoning_efforts
      check_triggers
      check_config_item_references
      check_mcp_values
      check_launch_lines
      check_inputs
      check_files
      check_asset_names
      check_authored_skills
      check_connector_targets
      check_platform_tools
      check_gate_routes
      @errors
    end

    private

    def schema_errors
      Package.schema.validate(@definition).map do |error|
        pointer = error["data_pointer"].presence || "/"
        "#{pointer}: #{error['error']}"
      end
    end

    def keys(section) = @package.section(section).pluck("key")

    def check_unique_keys
      %w[agents skills mcp_servers tools assets workflows].each { |section| check_unique(keys(section), section) }
      columns_label = @definition.key?("columns") ? "columns" : "board.columns"
      check_unique(@package.columns.pluck("key"), columns_label)
      # A project's column and board names are unique, compared as BoardColumn.named and Board compare them.
      check_unique_names(@package.columns.pluck("name"), columns_label)
      check_unique(@package.boards.pluck("key"), "boards")
      check_unique_names(@package.boards.pluck("name"), "boards")
      check_unique(Array(@package.requires["repositories"]).pluck("key"), "requires.repositories")
      check_unique(@package.inputs.pluck("key"), "inputs")
      check_unique(@package.variables.pluck("name") + @package.secrets.pluck("name"), "config items")
      @package.section("workflows").each do |workflow|
        check_unique(workflow["steps"].pluck("key"), "workflow #{workflow['key']} steps")
      end
    end

    def check_unique(values, label)
      values.tally.select { |_, n| n > 1 }.each_key { |value| @errors << "#{label}: duplicate key #{value}" }
    end

    def check_unique_names(names, label)
      names.group_by { |name| name.to_s.strip.downcase }.each_value do |same|
        @errors << "#{label}: duplicate name #{same.first.strip}" if same.size > 1
      end
    end

    # A board holds columns of the template, and a key a project can take. A package
    # with several boards leaves `board` out; with one it may repeat that board, as the
    # exporter does for older installations, and then both must say the same.
    def check_boards
      columns = @package.columns.pluck("key")
      @package.boards.each do |board|
        @errors << "board #{board['key']}: key #{board['key']} is reserved" if Board::RESERVED_KEYS.include?(board["key"])
        unknown_refs(board["columns"], columns, "board #{board['key']} columns")
      end
      return unless @definition.key?("boards") && @package.board

      only = @package.boards.first
      by_key = @package.columns.index_by { |column| column["key"] }
      same = @package.boards.one? && [ nil, only["name"] ].include?(@package.board["name"]) &&
             Array(@package.board["columns"]) == only["columns"].map { |key| by_key[key] }
      @errors << "board: must repeat the template's only board and its columns, or be left out" unless same
    end

    def check_step_references
      repository_keys = Array(@package.requires["repositories"]).pluck("key")
      references = { "tools" => keys("tools"), "skills" => keys("skills"), "mcp_servers" => keys("mcp_servers"),
                     "assets" => keys("assets"), "repositories" => repository_keys }

      @package.section("workflows").each do |workflow|
        references.each do |field, known|
          unknown_refs(Array(workflow.dig("base", field)), known, "workflow #{workflow['key']} base.#{field}")
        end
        unknown_refs(workflow.dig("base", "mcp_tool_limits").to_h.keys, Array(workflow.dig("base", "mcp_servers")),
                     "workflow #{workflow['key']} base.mcp_tool_limits")
        workflow["steps"].each do |step|
          label = "workflow #{workflow['key']} step #{step['key']}"
          unknown_refs(Array(step["agent"]), keys("agents"), "#{label} agent")
          references.each { |field, known| unknown_refs(Array(step[field]), known, "#{label} #{field}") }
          unknown_refs(step["mcp_tool_limits"].to_h.keys, Array(step["mcp_servers"]), "#{label} mcp_tool_limits")
        end
      end
    end

    # The rule the editor and the personal MCP server apply (MCP::ToolLimit.limitable?).
    # Left to the installer, a limited stdio server is left out of every session of the
    # step instead of being narrowed.
    def check_tool_limit_transports
      transports = @package.section("mcp_servers").to_h { |server| [ server["key"], server_transport(server) ] }
      @package.section("workflows").each do |workflow|
        limits = { "workflow #{workflow['key']} base.mcp_tool_limits" => workflow.dig("base", "mcp_tool_limits") }
        workflow["steps"].each do |step|
          limits["workflow #{workflow['key']} step #{step['key']} mcp_tool_limits"] = step["mcp_tool_limits"]
        end
        limits.each do |label, by_server|
          by_server.to_h.each_key do |key|
            transport = transports[key]
            next if transport.nil? || transport == "http"

            @errors << "#{label}: #{key} uses the #{transport} transport, and only a server on http can take a tool limit"
          end
        end
      end
    end

    def server_transport(server)
      if (custom = server["custom"])
        custom["transport"].presence || "http"
      elsif (connector = server["connector"])
        manifest = JSON.parse(@package.file(connector.dig("manifest", "path")).to_s)
        MCP::ConnectorManifest.find_target(manifest, connector["target"])&.dig("transport")
      end
    rescue JSON::ParserError
      nil
    end

    def unknown_refs(used, known, label)
      (used - known).each { |ref| @errors << "#{label}: unknown key #{ref}" }
    end

    def check_depends_on
      @package.section("workflows").each do |workflow|
        steps = workflow["steps"].index_by { |step| step["key"] }
        steps.each_value do |step|
          unknown_refs(Array(step["depends_on"]), steps.keys, "workflow #{workflow['key']} step #{step['key']} depends_on")
        end
        @errors << "workflow #{workflow['key']}: depends_on has a cycle" if cyclic?(steps)
      end
    end

    # The rule Step applies (ReasoningEffortValidator), checked here so that a package
    # whose level its runtime and model do not take is refused before catalog sync and
    # planning instead of failing at install. The schema's dependentRequired guarantees
    # the runtime and model keys are set next to a level, and its enum that the runtime
    # is a known one; a blank model has no levels, so it is refused here.
    def check_reasoning_efforts
      @package.section("workflows").each do |workflow|
        workflow["steps"].each do |step|
          level = step["reasoning_effort"]
          next if level.blank?

          runtime = AgentRuntime.fetch(step["required_agent_runtime"])
          model = step["preferred_model"]
          next if model.present? && runtime.reasoning_effort?(level)

          label = "workflow #{workflow['key']} step #{step['key']} reasoning_effort"
          @errors << "#{label}: #{unsupported_effort(runtime, level, model)}"
        end
      end
    end

    def unsupported_effort(runtime, level, model)
      return "needs an explicitly chosen model" if model.blank?

      levels = runtime.reasoning_effort_grammar
      target = "#{runtime.id} with model #{model}"
      return "#{target} takes no reasoning effort" if levels.empty?

      "#{level} is not available for #{target} (choose one of: #{levels.join(', ')})"
    end

    def cyclic?(steps)
      state = {}
      visit = lambda do |key|
        return true if state[key] == :visiting
        return false if state[key] == :done || !steps.key?(key)

        state[key] = :visiting
        cycle = Array(steps[key]["depends_on"]).any? { |dep| visit.call(dep) }
        state[key] = :done
        cycle
      end
      steps.keys.any? { |key| visit.call(key) }
    end

    def check_triggers
      columns = @package.columns.pluck("key")
      column_triggers = @package.section("triggers").select { |trigger| trigger["kind"] == "column" }
      column_triggers.pluck("column").tally.select { |_, n| n > 1 }.each_key do |column|
        @errors << "triggers: column #{column} has more than one column trigger; a column runs one workflow"
      end
      @package.section("triggers").each_with_index do |trigger, index|
        label = "triggers[#{index}]"
        unknown_refs(Array(trigger["workflow"]), keys("workflows"), "#{label} workflow")
        unknown_refs(Array(trigger["column"]), columns, "#{label} column")
        unknown_refs(Array(trigger["subject_column"]), columns, "#{label} subject_column")
        @errors << "#{label}: a schedule trigger needs cron" if trigger["kind"] == "schedule" && trigger["cron"].blank?
        @errors << "#{label}: a chat trigger needs chat_provider" if trigger["kind"] == "chat" && trigger["chat_provider"].blank?
      end
    end

    def check_config_item_references
      known = @package.config_item_names
      used = @package.section("tools").flat_map { |tool| Array(tool["required_config_items"]) }
      @package.section("workflows").each do |workflow|
        used += Array(workflow.dig("base", "config_items"))
        workflow["steps"].each { |step| used += Array(step["config_items"]) }
      end
      custom_servers.each do |server|
        (server["headers"].to_h.values + server["env"].to_h.values).each { |value| used += value.scan(CONFIG_ITEM_REF).flatten }
      end
      (used.uniq - known).each { |name| @errors << "config item #{name} is used but not declared in variables or requires.secrets" }
    end

    def check_mcp_values
      custom_servers.each do |server|
        { "headers" => server["headers"], "env" => server["env"] }.each do |field, values|
          values.to_h.each do |name, value|
            next if value.match?(REFERENCE_VALUE)

            @errors << "mcp server #{server['name']} #{field}.#{name}: must be a config_item:NAME reference or an " \
                       "{{inputs.*}} placeholder, not a literal value"
          end
        end
      end
    end

    # The launch-line rules MCPServer applies when a row is written. A project row
    # older than those rules still runs and exports as it is, so without this check
    # its template validates and then fails on the last step of every install.
    # A line that takes an install input is only complete at install, which checks it.
    def check_launch_lines
      custom_servers.each do |server|
        next unless server["transport"] == "stdio"
        next if ([ server["command"] ] + Array(server["args"])).any? { |token| Substitution.keys_in(token.to_s).any? }

        MCP::LaunchLine.new(server["command"], server["args"]).errors.each do |message|
          @errors << "mcp server #{server['name']} command: #{message}"
        end
      end
    end

    def custom_servers = @package.section("mcp_servers").filter_map { |server| server["custom"] }

    def check_inputs
      declared = @package.inputs.pluck("key")
      Substitution.each_string(@definition) do |value, path|
        used = Substitution.keys_in(value)
        next if used.empty?

        @errors << "#{path.join('.')}: {{inputs.*}} is not substituted in this field" unless Substitution.allowed?(path)
        (used - declared).each { |key| @errors << "#{path.join('.')}: unknown input #{key}" }
      end
      @package.inputs.each do |input|
        next unless input["type"] == "select"

        @errors << "input #{input['key']}: a select needs options" if input["options"].blank?
        if input.key?("default") && Array(input["options"]).exclude?(input["default"])
          @errors << "input #{input['key']}: default is not one of its options"
        end
      end
    end

    def check_files
      referenced_files.each do |path, expected_sha|
        if @package.file(path).nil?
          @errors << "file #{path} is referenced but missing from the package"
        elsif expected_sha && @package.sha256(path) != expected_sha
          @errors << "file #{path} does not match its sha256"
        end
      end
    end

    def check_asset_names
      @package.section("assets").each do |asset|
        next if SafeRelativePath.valid?(asset["name"])

        @errors << "asset #{asset['key']}: name #{asset['name'].inspect} #{Asset::NAME_MESSAGE}"
      end
    end

    # An authored SKILL.md becomes a manual Skill at install, so it must parse and
    # carry a name that model accepts — or the install fails after review.
    def check_authored_skills
      @package.section("skills").each do |skill|
        Array(skill["files"]).each do |file|
          next if SafeRelativePath.valid?(file["path"]) && file["path"] != "SKILL.md"

          @errors << "skill #{skill['key']}: file path #{file['path'].inspect} must be relative, inside the skill, and not SKILL.md"
        end
        next unless skill["path"] && @package.file(skill["path"])

        markdown = Skills::SkillMarkdown.parse(@package.file(skill["path"]).dup.force_encoding(Encoding::UTF_8))
        markdown.errors.each { |error| @errors << "#{skill['path']}: #{error}" }
        next if markdown.name.nil? || markdown.name.match?(Skill::MANUAL_NAME_FORMAT)

        @errors << "#{skill['path']}: name #{markdown.name.inspect} must be lowercase words joined by dashes"
      end
    end

    # A registry connector installs from its manifest snapshot without asking a
    # registry, so the named target must be there and its package release pinned.
    def check_connector_targets
      @package.section("mcp_servers").each do |server|
        connector = server["connector"] or next
        manifest = JSON.parse(@package.file(connector.dig("manifest", "path")).to_s)
        target = MCP::ConnectorManifest.find_target(manifest, connector["target"])
        next @errors << "connector #{server['key']}: target #{connector['target']} is not in its manifest" unless target
        next unless MCP::ConnectorAttributes.unpinned?(target)

        @errors << "connector #{server['key']}: its package release is not pinned — export it from a project where it is installed"
      rescue JSON::ParserError
        @errors << "connector #{server['key']}: manifest snapshot is not valid JSON"
      end
    end

    # A platform tool the session gets on its own (page_publish, page_reply) cannot be
    # attached, so a package that lists one fails at install. A name this installation
    # does not know is left to the planner: a newer installation may have it.
    def check_platform_tools
      @package.section("tools").each do |tool|
        definition = tool["platform"] && Tools::Registry.fetch(tool["platform"]) or next
        next if definition.audience == :session && definition.user_attachable

        @errors << "tool #{tool['key']}: #{tool['platform']} is not a tool a step can list" \
                   "#{' — sessions get it on their own' if definition.audience == :session}"
      end
    end

    # Gates::Route finds the column by its exact name when the agent opens the gate, and
    # refuses one that is not in the project, so a template with boards routes to its own
    # columns.
    def check_gate_routes
      columns = @package.columns.pluck("name")
      return if columns.empty?

      Validator.gate_routes(@package).each do |route|
        next if columns.include?(route.column)

        @errors << "workflow #{route.workflow} step #{route.step}: #{route.param} names column " \
                   "#{route.column.inspect}, which is not one of the template's columns"
      end
    end

    # path → expected sha256 (nil when the file is authored, not a snapshot)
    def referenced_files
      refs = {}
      @package.section("skills").each do |skill|
        refs[skill["path"]] = nil if skill["path"]
        refs[skill.dig("snapshot", "path")] = skill.dig("snapshot", "sha256") if skill["snapshot"]
        Array(skill["files"]).each { |file| refs[file["from"]] = nil }
      end
      @package.section("mcp_servers").each do |server|
        manifest = server.dig("connector", "manifest")
        refs[manifest["path"]] = manifest["sha256"] if manifest
      end
      @package.section("tools").each { |tool| Array(tool["files"]).each { |f| refs[f["from"]] = nil } }
      @package.section("assets").each { |asset| refs[asset["path"]] = nil }
      refs
    end
  end
end
