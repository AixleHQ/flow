# frozen_string_literal: true

module Templates
  # Plain-hash views of catalog entries, plans and checklists, shared by the web
  # pages and the personal MCP so both describe a template the same way.
  module Presenter
    SECTION_LABELS = {
      "agents" => "agents", "skills" => "skills", "tools" => "tools", "mcp_servers" => "MCP servers",
      "assets" => "assets", "workflows" => "workflows", "triggers" => "triggers"
    }.freeze

    module_function

    # @param publishers [Hash{String => CatalogNamespace}] preloaded, to avoid a query per row
    def summary(template, publishers: nil)
      package = template.to_package
      publisher = publishers ? publishers[template.namespace] : template.publisher
      {
        identifier: template.identifier, namespace: template.namespace, slug: template.slug,
        publisher: template.community? ? publisher_view(publisher, template.namespace) : owner_view(template),
        source: template.source, published_by: template.community? ? nil : template.published_by&.name,
        published_at: template.community? ? nil : template.updated_at&.iso8601,
        name: template.name, summary: template.summary, kind: template.kind,
        version: template.version, commit_sha: template.commit_sha, categories: template.categories,
        install_count: template.install_count, requires: requires(package), includes: includes(package)
      }
    end

    def publisher_view(publisher, namespace)
      { name: namespace, display_name: publisher&.display_name || namespace, url: publisher&.url,
        verified: publisher&.verified || false }
    end

    # A company's or an agency's own catalog names its owner, not a repository namespace.
    def owner_view(template)
      owner = template.company || template.agency
      { name: template.namespace, display_name: owner&.name || template.namespace, url: nil, verified: false }
    end

    def detail(template)
      package = template.to_package
      summary(template).merge(
        readme: template.readme, setup: template.setup_markdown,
        inputs: package.inputs.map { |i| i.slice("key", "label", "description", "type", "options", "default", "required") },
        contents: contents(package),
        board_columns: package.columns.pluck("name"),
        boards: boards(package),
        revoked: template.revoked?, revocation_reason: template.revocation_reason,
        runs_third_party_images: package.section("tools").any? { |t| t["docker_image"] }
      )
    end

    def requires(package)
      {
        integrations: Array(package.requires["integrations"]),
        repositories: Array(package.requires["repositories"]).map { |r| r.slice("key", "purpose") },
        secrets: package.secrets.map { |s| s.slice("name", "description", "prompt_at_install") }
      }
    end

    # Counts per section, for list rows.
    def includes(package)
      counts = SECTION_LABELS.keys.to_h { |section| [ section, package.section(section).size ] }
      counts["columns"] = package.columns.size
      counts["steps"] = package.section("workflows").sum { |w| w["steps"].size }
      counts.reject { |_, n| n.zero? }
    end

    # Names per section, for the detail page's "what gets created".
    def contents(package)
      {
        agents: package.section("agents").pluck("name"),
        skills: package.section("skills").map { |s| { name: Planner.skill_name(package, s), from_registry: s["registry"].present? } },
        tools: package.section("tools").map { |t| { name: t["platform"] || t["name"], platform: t["platform"].present?, image: t["docker_image"] } },
        mcp_servers: package.section("mcp_servers").map { |m| { name: m.dig("custom", "name") || m.dig("connector", "name") || m["internal"], connector: m["connector"].present?, built_in: m["internal"].present? } },
        assets: package.section("assets").pluck("name"),
        workflows: package.section("workflows").map { |w| { name: w["name"], steps: w["steps"].pluck("name") } },
        triggers: package.section("triggers").map { |t| t.slice("kind", "workflow", "column", "cron") },
        variables: package.variables.pluck("name")
      }
    end

    # The template's boards with their column names, in board order.
    def boards(package)
      names = package.columns.to_h { |column| [ column["key"], column["name"] ] }
      package.boards.map { |board| { name: board["name"], key: board["key"], columns: board["columns"].map { |key| names[key] } } }
    end

    # Keyed data (column keys, board keys) travels as values in lists, never as hash
    # keys: Inertia camelizes every hash key it ships.
    def plan(plan)
      {
        template: { identifier: plan.catalog_template.identifier, version: plan.catalog_template.version,
                    commit_sha: plan.catalog_template.commit_sha },
        target: plan.target_kind, project_id: plan.project&.id, project_name: plan.project&.name || plan.project_name,
        company_id: plan.company.id, digest: plan.digest, resolved: plan.resolved?,
        items: plan.items.map(&:to_h), conflicts: plan.conflicts.map(&:to_h),
        board_action: plan.board_action, boards: plan.boards.map(&:to_h),
        project_boards: plan.project_boards.map { |board| { key: board.key, name: board.name } },
        columns: plan_columns(plan), workflow_conflicts: plan.workflow_conflicts.map(&:to_h),
        choices_open: plan.choices_open?,
        pages: plan.pages, warnings: plan.warnings,
        checklist: plan.checklist.map { |item| item.slice(:kind, :ref, :detail) }
      }
    end

    # Each template column, and whether the install creates it or shares the project's
    # column of the same name.
    def plan_columns(plan)
      plan.package.columns.filter_map do |column|
        target = plan.column_map[column["key"]]
        next if target.nil?

        { key: column["key"], name: column["name"], action: target == "create" ? "create" : "reuse",
          existing_id: (target unless target == "create") }.compact
      end
    end

    def setup_item(item)
      { id: item.id, kind: item.kind, ref: item.ref, status: item.status, detail: item.detail.except("attach_to"),
        label: setup_label(item) }
    end

    def setup_label(item)
      detail = item.detail
      case item.kind
      when "secret" then "Add the secret #{detail['name']}"
      when "integration"
        if detail["provider"] == Trackers::CAPABILITY
          "Connect a task tracker (Jira or Azure DevOps)"
        elsif detail["provider"] == Chat::CAPABILITY
          "Connect Slack or Microsoft Teams"
        else
          "Connect #{Chat.provider(detail['provider'])&.label || detail['provider'].to_s.titleize}"
        end
      when "repository" then "Attach a repository (#{detail['key']})"
      when "oauth" then "Sign in to #{detail['name']}"
      when "probe" then "Could not reach #{detail['name']}"
      when "trigger" then "Activate the #{detail['kind']} trigger of #{detail['workflow_name'] || detail['workflow']}"
      when "board" then "Board changes were skipped"
      when "pages" then "Turn on interactive pages for this project"
      else item.ref
      end
    end
  end
end
