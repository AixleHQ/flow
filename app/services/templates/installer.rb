# frozen_string_literal: true

module Templates
  # Installs a catalog template (design §7.3). Everything is created in one
  # transaction from the mirrored package alone — nothing is fetched (D17) — and
  # the only network step, the OAuth probe of the created MCP servers, runs after
  # commit in Templates::ProbeServersJob.
  #
  #   plan = Templates::Installer.new(...).plan     # what the page shows
  #   result = Templates::Installer.new(..., confirmed_digest: plan.digest).apply
  #
  # `apply` re-plans inside the transaction; if the plan moved since the user
  # confirmed it (a same-named agent appeared, the mirror synced a new version)
  # it raises PlanChanged instead of installing something nobody reviewed.
  class Installer
    PlanChanged = Class.new(Planner::Error)
    UnresolvedConflicts = Class.new(Planner::Error)
    # A template board with no choice, or one whose name or key the project already uses.
    OpenChoices = Class.new(Planner::Error)

    Result = Struct.new(:install, :project, :plan, :created, :server_ids, keyword_init: true)

    STEP_SETTINGS = %w[on_failure skip_policy max_retries preferred_model reasoning_effort required_agent_runtime
                       allow_non_interactive bmad_enabled input_asset_specs output_asset_specs interface].freeze

    # @param secrets [Hash{String => String}] secret values typed on the install page
    # @param idempotency_key [String] one per install attempt: a double click or a
    #   retried MCP call returns the first install instead of creating a second
    # @param boards / workflow_choice [Hash] the choices for a project that has boards (Planner's)
    # @param replace [Boolean] update an earlier install in its project (Planner's `replace`)
    def initialize(catalog_template:, user:, target:, idempotency_key:, inputs: {}, secrets: {}, resolutions: {},
                   boards: {}, workflow_choice: {}, expected: nil, confirmed_digest: nil, actor: nil, replace: false)
      @catalog_template = catalog_template
      @boards = boards
      @workflow_choice = workflow_choice
      @replace = replace
      @user = user
      @actor = actor || Versions::Actor.ui(user)
      @target = target
      @inputs = inputs
      @secrets = secrets.to_h.transform_keys(&:to_s).compact_blank
      @resolutions = resolutions
      @expected = expected
      @confirmed_digest = confirmed_digest
      @idempotency_key = idempotency_key.to_s
    end

    attr_reader :idempotency_key

    def plan(require_inputs: true)
      Planner.new(catalog_template: @catalog_template, user: @user, target: @target, inputs: @inputs,
                  resolutions: @resolutions, boards: @boards, workflow_choice: @workflow_choice, expected: @expected,
                  provided_secrets: @secrets.keys, require_inputs: require_inputs, replace: @replace).call
    end

    def apply
      raise ArgumentError, "idempotency_key is required" if @idempotency_key.blank?

      previous = TemplateInstall.find_by(installed_by: @user, idempotency_key: @idempotency_key)
      return Result.new(install: previous, project: previous.project, created: false) if previous

      # Held past the commit, which is when the records report their creation.
      result = Current.set(analytics_origin: "template") { ActiveRecord::Base.transaction { install!(plan) } }
      ProbeServersJob.perform_later(result.install.id, result.server_ids) if result.server_ids.any?
      result
    rescue ActiveRecord::RecordNotUnique
      previous = TemplateInstall.find_by!(installed_by: @user, idempotency_key: @idempotency_key)
      Result.new(install: previous, project: previous.project, created: false)
    end

    private

    def install!(plan)
      raise UnresolvedConflicts, "Resolve every conflict before installing" unless plan.resolved?
      raise OpenChoices, BoardPlanner.open_choices(plan).join("\n") if plan.choices_open?
      raise PlanChanged, "What this install would do changed since you reviewed it — review it again" if @confirmed_digest && @confirmed_digest != plan.digest

      @plan = plan
      @package = plan.package
      @ids = Hash.new { |h, k| h[k] = {} }
      @project = plan.project || create_project!
      @builder = ProjectResources::Builder.new(@project, actor: @actor)

      install = @project.template_installs.create!(
        installed_by: @user, namespace: @catalog_template.namespace, slug: @catalog_template.slug,
        version: @catalog_template.version,
        commit_sha: @catalog_template.commit_sha, package_digest: @catalog_template.package_digest,
        idempotency_key: @idempotency_key
      )

      create_config_items
      create_boards
      create_assets
      create_agents
      create_skills
      create_tools
      create_mcp_servers
      create_workflows
      triggers = create_triggers
      create_setup_items(install, triggers)
      @catalog_template.increment!(:install_count)

      Result.new(install: install, project: @project, plan: plan, created: true, server_ids: created_server_ids)
    end

    def create_project!
      @plan.company.projects.create!(
        name: @plan.project_name, owner: @user,
        description: substitute(@package.definition.dig("project", "description")),
        preferred_artifacts_language: @package.definition.dig("project", "preferred_artifacts_language").presence || "en",
        interactive_pages_enabled: @plan.pages == "enable"
      )
    end

    def substitute(value) = Substitution.apply(value, @plan.inputs)

    # Returns the id to reference for a package key: the reused row, or the one
    # created for it. nil when the item was not planned.
    def planned(section, key) = @plan.item(section, key)

    def install_name(section, key) = planned(section, key).install_name

    def reuse?(section, key)
      item = planned(section, key)
      @ids[section][key] = item.existing_id if item.action == "reuse"
      item.action == "reuse"
    end

    # The row an update rewrites, or nil when the item is created.
    def replaced(section, key, model)
      item = planned(section, key)
      model.find(item.existing_id) if item.action == "replace"
    end

    # ---- config items -----------------------------------------------------

    def create_config_items
      @package.variables.each do |variable|
        next if reuse?("config_items", variable["name"])

        @ids["config_items"][variable["name"]] = @project.config_items.create!(
          name: variable["name"], item_type: "variable", value: substitute(variable["value"]),
          description: variable["description"]
        ).id
      end
      @package.secrets.each do |secret|
        next if reuse?("config_items", secret["name"])
        next if @secrets[secret["name"]].blank?

        @ids["config_items"][secret["name"]] = @project.config_items.create!(
          name: secret["name"], item_type: "secret", value: @secrets[secret["name"]], description: secret["description"]
        ).id
      end
    end

    # ---- board ------------------------------------------------------------

    # Every template column the project lacks is created first, so a column that
    # several template boards hold is one column of the project, on each of them.
    def create_boards
      return if %w[none skip].include?(@plan.board_action)

      @package.columns.each do |column|
        target = @plan.column_map[column["key"]]
        @ids["columns"][column["key"]] = target == "create" ? @project.board_columns.create!(board_column_attributes(column)).id : target
      end
      @plan.boards.each { |choice| install_board(choice, choice.columns.map { |key| @ids["columns"].fetch(key) }) }
    rescue Boards::Error => e
      raise OpenChoices, e.message
    end

    def install_board(choice, column_ids)
      compose = Boards::Compose.new(@project, actor: @user, actor_type: :human, source: "template")
      if choice.action == "merge"
        board = @project.boards.find(choice.target.id)
        held = board.ordered_column_ids
        compose.update!(board, version: board.lock_version, column_ids: held + (column_ids - held)) if (column_ids - held).any?
      elsif @project.boards.exists?
        compose.create!(name: choice.install_name, key: choice.install_key, column_ids: column_ids)
      else
        board = Board.create_from_columns(project: @project, name: choice.install_name, key: choice.install_key, columns: [])
        column_ids.each { |id| board.place!(@project.board_columns.find(id)) }
      end
    end

    def board_column_attributes(column) = { name: column["name"], purpose: substitute(column["purpose"]) }

    # ---- resources --------------------------------------------------------

    def create_assets
      @package.section("assets").each do |entry|
        next if reuse?("assets", entry["key"])

        if (asset = replaced("assets", entry["key"], Asset))
          attach_file(asset, entry["path"])
          @ids["assets"][entry["key"]] = asset.id
          next
        end

        asset = @project.assets.create!(name: install_name("assets", entry["key"]), folder: entry["folder"].presence,
                                        tags: Array(entry["tags"]), created_by: @user)
        attach_file(asset, entry["path"])
        @ids["assets"][entry["key"]] = asset.id
      end
    end

    def attach_file(asset, path)
      bytes = @package.file(path)
      filename = File.basename(path)
      file = Tempfile.new([ "template-asset-", File.extname(filename) ])
      file.binmode
      file.write(bytes)
      file.rewind
      file.define_singleton_method(:original_filename) { filename }
      AssetVersion.create!(asset: asset, uploaded_by: @user, file: file, file_size: bytes.bytesize,
                           content_type: Marcel::MimeType.for(name: filename))
    ensure
      file&.close!
    end

    def create_agents
      @package.section("agents").each do |entry|
        next if reuse?("agents", entry["key"])

        attrs = entry.slice("title", "icon").merge(
          "name" => install_name("agents", entry["key"]),
          "persona" => substitute(entry["persona"]),
          "principles" => substitute(entry["principles"]),
          "communication_style" => substitute(entry["communication_style"])
        )
        existing = replaced("agents", entry["key"], Agent)
        @ids["agents"][entry["key"]] = (existing ? @builder.update_agent!(existing, attrs) : @builder.agent!(attrs)).id
      end
    end

    def create_skills
      @package.section("skills").each do |entry|
        next if reuse?("skills", entry["key"])

        path = entry["path"] || entry.dig("snapshot", "path")
        content = @package.file(path).to_s.dup.force_encoding(Encoding::UTF_8)
        markdown = Skills::SkillMarkdown.parse(content)
        # The skill directory as reviewed. A skill with no `files` would make the
        # session run `npx skills add`, i.e. install whatever upstream holds today.
        skill_files = { "SKILL.md" => markdown.content }
        Array(entry["files"]).each { |file| skill_files[file["path"]] = @package.file(file["from"]).to_s.dup.force_encoding(Encoding::UTF_8) }
        attrs = { name: install_name("skills", entry["key"]), title: markdown.name || entry["key"],
                  description: markdown.description, content: markdown.content, files: skill_files }
        if entry["registry"]
          source = entry["registry"].split("@").first
          attrs.merge!(origin: "registry", package: entry["registry"], source: source,
                       source_url: "https://github.com/#{source}", content_hash: entry.dig("snapshot", "sha256"))
        else
          attrs[:origin] = "manual"
        end
        existing = replaced("skills", entry["key"], Skill)
        @ids["skills"][entry["key"]] = (existing ? @builder.update_skill!(existing, attrs) : @builder.skill!(attrs)).id
      end
    end

    def create_tools
      @package.section("tools").each do |entry|
        if entry["platform"]
          @ids["tools"][entry["key"]] = @plan.platform_tools.fetch(entry["platform"]).id
          next
        end
        next if reuse?("tools", entry["key"])

        attrs = entry.slice("display_name", "description", "docker_image", "command", "input_schema",
                            "required_config_items", "requires_integration")
                     .merge("name" => install_name("tools", entry["key"]), "execution_mode" => "container")
        files = Array(entry["files"]).map { |f| { path: f["path"], content: @package.file(f["from"]).to_s } }
        existing = replaced("tools", entry["key"], Tool)
        tool = existing ? @builder.update_tool!(existing, attrs, files: files) : @builder.tool!(attrs, files: files)
        @ids["tools"][entry["key"]] = tool.id
      end
    end

    def create_mcp_servers
      @package.section("mcp_servers").each do |entry|
        if entry["internal"]
          @ids["mcp_servers"][entry["key"]] = @plan.internal_servers.fetch(entry["internal"]).id
          next
        end
        next if reuse?("mcp_servers", entry["key"])

        @ids["mcp_servers"][entry["key"]] = (entry["connector"] ? install_connector(entry) : install_custom_server(entry)).id
      end
    end

    def install_connector(entry)
      connector = entry["connector"]
      manifest = JSON.parse(@package.file(connector.dig("manifest", "path")))
      MCP::ConnectorInstaller.create_from_manifest(
        project: @project, manifest: manifest, target_id: connector["target"],
        values: connector["values"].to_h.transform_values { |v| substitute(v) }, fallback_name: connector["name"],
        actor: @actor
      )
    end

    def install_custom_server(entry)
      custom = entry["custom"]
      attributes = {
        name: install_name("mcp_servers", entry["key"]),
        description: custom["description"], transport: custom["transport"],
        url: substitute(custom["url"]), command: custom["command"],
        args: Array(custom["args"]).map { |arg| substitute(arg) },
        headers: custom["headers"].to_h.transform_values { |v| substitute(v) },
        env: custom["env"].to_h.transform_values { |v| substitute(v) },
        auth_type: custom["auth_type"].presence || "none"
      }
      existing = replaced("mcp_servers", entry["key"], MCPServer)
      existing ? @builder.update_mcp_server!(existing, attributes) : @builder.mcp_server!(attributes)
    end

    # ---- workflows --------------------------------------------------------

    def create_workflows
      @package.section("workflows").each do |entry|
        if (existing = replaced("workflows", entry["key"], Workflow))
          replace_workflow(existing, entry)
          next
        end

        workflow = @project.workflows.new(
          name: install_name("workflows", entry["key"]), description: substitute(entry["description"]),
          config: workflow_config(entry)
        )
        Versions.save!(workflow, actor: @actor) do
          workflow.save!
          create_steps(workflow, entry["steps"])
        end
        @ids["workflows"][entry["key"]] = workflow.id
      end
    end

    def workflow_config(entry)
      base = entry["base"].to_h
      {
        "base_tool_ids" => ids("tools", base["tools"]), "base_skill_ids" => ids("skills", base["skills"]),
        "base_mcp_server_ids" => ids("mcp_servers", base["mcp_servers"]),
        "base_mcp_tool_limits" => tool_limits(base["mcp_tool_limits"]),
        "base_asset_ids" => ids("assets", base["assets"]),
        "base_config_item_ids" => ids("config_items", base["config_items"]),
        "base_repository_ids" => [], "inherit_all_project_resources" => false
      }
    end

    # An update writes the package's steps onto the workflow an earlier install
    # made, as one new version, the way the builder's Save does: a step keeps its
    # row when its name is unchanged, the rest are retired, and a run already
    # going keeps the rows it started on. Its repositories and triggers stay.
    def replace_workflow(workflow, entry)
      live = workflow.steps.not_deleted.order(:position).to_a
      specs = entry["steps"].map do |step_entry|
        match = live.find { |step| step.name == step_entry["name"] }
        live.delete(match)
        step_spec(step_entry).merge("id" => match&.id, "key" => "package-#{step_entry['key']}",
                                    "depends_on_step_ids" => Array(step_entry["depends_on"]).map { |key| "package-#{key}" })
      end
      config = workflow_config(entry).merge("base_repository_ids" => workflow.config.to_h["base_repository_ids"] || [])
      payload = { "name" => workflow.name, "description" => substitute(entry["description"]), "config" => config, "steps" => specs }
      WorkflowAggregateSave.new(workflow, payload).validate!
      Versions.save!(workflow, actor: @actor) do
        key_map = WorkflowAggregateSave.new(workflow, payload).apply!
        step_ids = entry["steps"].to_h { |step_entry| [ step_entry["key"], key_map.fetch("package-#{step_entry['key']}") ] }
        Step.where(id: step_ids.values).find_each do |step|
          instructions = install_references(step.instructions, step_ids)
          step.update!(instructions: instructions) if instructions != step.instructions
        end
      end
      @ids["workflows"][entry["key"]] = workflow.id
    end

    def step_spec(entry)
      entry.slice(*STEP_SETTINGS).merge(
        "name" => entry["name"], "instructions" => substitute(entry["instructions"]),
        "agent_id" => entry["agent"] && @ids["agents"].fetch(entry["agent"]),
        "tool_ids" => ids("tools", entry["tools"]), "skill_ids" => ids("skills", entry["skills"]),
        "mcp_server_ids" => ids("mcp_servers", entry["mcp_servers"]), "asset_ids" => ids("assets", entry["assets"]),
        "mcp_tool_limits" => tool_limits(entry["mcp_tool_limits"]),
        "config_item_ids" => ids("config_items", entry["config_items"]),
        "sub_steps" => Array(entry["sub_steps"]).each_with_index.map do |sub, index|
          { "name" => sub["name"], "instructions" => substitute(sub["instructions"]),
            "required" => sub.fetch("required", true), "position" => index + 1 }
        end
      )
    end

    def create_steps(workflow, entries)
      steps = entries.each_with_index.to_h do |entry, index|
        step = workflow.steps.create!(
          entry.slice(*STEP_SETTINGS).merge(
            "name" => entry["name"], "position" => index + 1, "instructions" => substitute(entry["instructions"]),
            "agent_id" => entry["agent"] && @ids["agents"].fetch(entry["agent"]),
            "tool_ids" => ids("tools", entry["tools"]), "skill_ids" => ids("skills", entry["skills"]),
            "mcp_server_ids" => ids("mcp_servers", entry["mcp_servers"]), "asset_ids" => ids("assets", entry["assets"]),
            "mcp_tool_limits" => tool_limits(entry["mcp_tool_limits"]),
            "config_item_ids" => ids("config_items", entry["config_items"]), "repository_ids" => []
          )
        )
        Array(entry["sub_steps"]).each_with_index do |sub, sub_index|
          step.sub_steps.create!(name: sub["name"], instructions: substitute(sub["instructions"]),
                                 required: sub.fetch("required", true), position: sub_index + 1)
        end
        [ entry["key"], step ]
      end
      step_ids = steps.transform_values(&:id)
      entries.each do |entry|
        attrs = {}
        attrs[:depends_on_step_ids] = entry["depends_on"].map { |key| step_ids.fetch(key) } if entry["depends_on"].present?
        step = steps[entry["key"]]
        instructions = install_references(step.instructions, step_ids)
        attrs[:instructions] = instructions if instructions != step.instructions
        step.update!(attrs) if attrs.any?
      end
    end

    # A package's references carry keys (Templates::Exporter#export_instructions);
    # each becomes the id of the row this install created or reused. A key that
    # was not installed becomes the name it stood for.
    def install_references(text, step_ids)
      InstructionReferences.rewrite_tokens(text) do |type, body|
        case type
        when "asset" then (id = @ids["assets"][body]) ? "{{asset:#{id}}}" : package_name("assets", body)
        when "mcp" then (id = @ids["mcp_servers"][body]) ? "{{mcp:#{id}}}" : package_name("mcp_servers", body)
        when "tool" then (id = @ids["tools"][body]) ? "{{tool:#{id}}}" : package_name("tools", body)
        when "skill" then (id = @ids["skills"][body]) ? "{{skill:#{id}}}" : package_name("skills", body)
        when "config_item" then (id = @ids["config_items"][body]) ? "{{config_item:#{id}}}" : body
        when "step" then (id = step_ids[body]) ? "{{step:#{id}}}" : body
        when "output"
          key, name = body.split(":", 2)
          (id = step_ids[key]) && name.present? ? "{{output:#{id}:#{name}}}" : name.to_s
        end
      end
    end

    def package_name(section, key)
      @package.section(section).find { |entry| entry["key"] == key }&.then { |entry| entry["name"] } || key
    end

    # Keys whose resource was not created (a secret with no value yet) are left
    # out; the checklist fills them in when the user adds the value.
    def ids(section, keys) = Array(keys).filter_map { |key| @ids[section][key] }

    # The package's tool limits by server key, as limits by the installed server's id.
    def tool_limits(limits)
      limits.to_h.each_with_object({}) do |(key, tools), by_id|
        id = @ids["mcp_servers"][key]
        by_id[id] = tools if id
      end
    end

    # ---- triggers ---------------------------------------------------------

    # Every trigger is installed inactive (D8): event triggers disabled, column
    # triggers manual. Returns index → created trigger (nil when it could not be
    # created, e.g. its column was not available).
    def create_triggers
      @package.section("triggers").each_with_index.to_h do |entry, index|
        [ index, (create_trigger(entry) unless planned("workflows", entry["workflow"]).action == "replace") ]
      end
    end

    def create_trigger(entry)
      workflow = Workflow.find(@ids["workflows"].fetch(entry["workflow"]))
      if entry["kind"] == "column"
        column_id = @ids["columns"][entry["column"]]
        conflict = @plan.workflow_conflict(entry["column"])
        return nil if column_id.nil? || conflict&.choice == "project"

        ColumnWorkflowBinding.where(board_column_id: column_id).destroy_all if conflict
        attributes = { board_column_id: column_id, trigger_mode: "manual", cooldown_seconds: entry["cooldown_seconds"] }
      else
        attributes = entry.slice("name", "event_type", "trigger_mode", "subject_policy", "filter_predicate",
                                 "cooldown_seconds", "status_reporting", "chat_provider",
                                 "verification_strategy", "aixle_changes", "copy_attachments", "clickable_by",
                                 "lock_buttons").symbolize_keys
        attributes[:enabled] = false
        # Templates published before channels were connected per company still name one.
        if entry["kind"] == "chat" && attributes[:filter_predicate].is_a?(Hash)
          attributes[:filter_predicate] = attributes[:filter_predicate].reject { |key, _| TriggerBinding.chat_routing_key?(key) }
        end
        attributes[:subject_title_template] = substitute(entry["subject_title_template"]) if entry["subject_title_template"]
        attributes[:subject_column_id] = @ids["columns"][entry["subject_column"]] if entry["subject_column"]
        if entry["cron"]
          attributes[:schedule_config] = { "cron" => substitute(entry["cron"]), "timezone" => entry["timezone"].presence || "UTC",
                                           "skip_while_running" => entry["skip_while_running"] == true }
        end
        if entry["kind"] == "email"
          return nil unless EmailTriggers::Config.configured?

          attributes[:email] = { sender_policy: entry["sender_policy"].presence || "anyone" }
        end
      end
      WorkflowTriggers::Creator.call(project: @project, workflow: workflow, user: @user, kind: entry["kind"],
                                     attributes: attributes.compact)
    end

    # ---- checklist --------------------------------------------------------

    def create_setup_items(install, triggers)
      @plan.checklist.each_with_index do |item, position|
        detail = item[:detail].merge(checklist_detail(item, triggers))
        install.setup_items.create!(kind: item[:kind], ref: item[:ref], position: position, detail: detail)
      end
      # A server the template declares as OAuth needs a sign-in whatever the probe
      # says; the probe job upserts the same ref, so this never doubles up.
      created_server_ids.each do |id|
        server = MCPServer.find(id)
        next unless server.auth_type_oauth?

        install.setup_items.create!(kind: "oauth", ref: "oauth:#{server.id}", position: @plan.checklist.size,
                                    detail: { "server_id" => server.id, "name" => server.name })
      end
      if @plan.board_action == "skip"
        install.setup_items.create!(kind: "board", ref: "board", position: @plan.checklist.size,
                                    detail: { "reason" => "You cannot change this project's boards." })
      end
    end

    def created_server_ids
      @package.section("mcp_servers")
              .reject { |entry| entry["internal"] || planned("mcp_servers", entry["key"]).action == "reuse" }
              .map { |entry| @ids["mcp_servers"][entry["key"]] }
    end

    # Where the item's value has to be attached once the user provides it.
    def checklist_detail(item, triggers)
      case item[:kind]
      when "secret" then { "attach_to" => attach_targets { |refs| refs["config_items"].include?(item[:detail]["name"]) } }
      when "repository" then { "attach_to" => attach_targets { |refs| refs["repositories"].include?(item[:detail]["key"]) } }
      when "trigger" then trigger_detail(item, triggers)
      else {}
      end
    end

    def trigger_detail(item, triggers)
      index = item[:ref].delete_prefix("trigger:").to_i
      entry = @package.section("triggers")[index]
      result = triggers[index]
      return { "missing" => "No board column to bind to" } unless result

      { "record" => result.kind == "column" ? "column" : "binding", "trigger_id" => result.trigger.id,
        "workflow_name" => result.trigger.workflow.name,
        "activate_mode" => entry["trigger_mode"].presence || "auto",
        "webhook_endpoint_id" => result.webhook_endpoint&.id }.compact
    end

    # workflow and step ids whose package entry references the thing
    def attach_targets
      targets = { "workflow_ids" => [], "step_ids" => [] }
      @package.section("workflows").each do |entry|
        workflow = Workflow.find(@ids["workflows"][entry["key"]])
        targets["workflow_ids"] << workflow.id if yield(normalize_refs(entry["base"].to_h))
        entry["steps"].each do |step|
          next unless yield(normalize_refs(step))

          targets["step_ids"] << workflow.steps.find_by!(position: entry["steps"].index(step) + 1).id
        end
      end
      targets
    end

    def normalize_refs(hash) = { "config_items" => Array(hash["config_items"]), "repositories" => Array(hash["repositories"]) }
  end
end
