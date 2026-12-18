# frozen_string_literal: true

module Templates
  # Publishes resources of a project into a company's or an agency's own catalog
  # (docs/design/company-templates.md §5.3). A preview publishes nothing; publishing
  # takes the preview's digest, so what goes into the catalog is what the person saw.
  # Everything a chosen resource uses comes along: the exporter adds it, and refuses
  # what it cannot carry.
  class Publisher
    Error = Class.new(StandardError)
    NotAllowed = Class.new(Error)

    ID_KEYS = %w[workflow_ids agent_ids skill_ids tool_ids mcp_server_ids asset_ids config_item_ids].freeze
    # Addressed to a pull request into the public catalog, not to a company or an agency.
    COMMUNITY_ONLY_NOTE = /\AWrite README\.md/

    Preview = Struct.new(:template, :package, :notes, :errors, :digest, :audience, keyword_init: true) do
      def ok? = errors.empty?
    end

    # @param owner [Company, Agency] the catalog
    # @param selection [Hash] whole_project, include_board and the ID_KEYS lists
    # @param template [CatalogTemplate, nil] publish a new version of it
    # @param user [User, nil] nil only for the system (the move of the Workflow Catalog)
    # @param published_by [User, nil] who the system publishes for
    def initialize(owner:, project:, user:, name: nil, summary: nil, selection: {}, template: nil, published_by: nil)
      @owner = owner
      @published_by = published_by
      @project = project
      @user = user
      @template = template
      @selection = normalize(template && selection.blank? ? template.source_selection : selection)
      @name = (name.presence || template&.name).to_s.strip
      @summary = summary.nil? ? template&.summary : summary.presence
    end

    def preview
      authorize!
      row = target_row
      result = Exporter.new(project: @project, namespace: package_namespace, slug: row.slug, name: @name,
                            summary: @summary, include_assets: true, **exporter_selection).call
      package = result.package
      package.definition["version"] = (row.version || 0) + 1
      Preview.new(template: row, package: package, notes: result.notes.uniq.grep_v(COMMUNITY_ONLY_NOTE), errors: [],
                  digest: package.digest, audience: audience)
    rescue Exporter::ExportError => e
      Preview.new(template: row, package: nil, notes: [], errors: e.errors, digest: nil, audience: audience)
    end

    # @param confirm [String, nil] the preview's digest; the system publishes without one
    def publish!(confirm:)
      result = preview
      raise Error, result.errors.to_sentence if result.errors.any?
      if @user && confirm != result.digest
        raise Error, "The template changed since its preview — preview it again and confirm the new digest"
      end

      row = result.template
      row.assign_package(result.package, commit_sha: "#{owner_kind}-#{result.digest.first(12)}")
      row.assign_attributes(namespace: row_namespace, published_by: @user || @published_by || row.published_by, source_project: @project,
                            source_selection: @selection, revoked_at: nil, revocation_reason: nil)
      row.save!
      row
    end

    def self.summarize(package)
      definition = package.definition
      requires = definition["requires"].to_h
      {
        kind: package.kind,
        workflows: Array(definition["workflows"]).map { |w| w["name"] },
        board_columns: package.columns.pluck("name"),
        boards: Presenter.boards(package),
        agents: Array(definition["agents"]).map { |a| a["name"] },
        skills: Array(definition["skills"]).map { |s| s["key"] },
        tools: Array(definition["tools"]).map { |t| t["platform"] || t["name"] },
        mcp_servers: Array(definition["mcp_servers"]).map { |s| s["internal"] || s.dig("custom", "name") || s.dig("connector", "name") },
        variables: Array(definition["variables"]).map { |v| { name: v["name"], value: v["value"] } },
        secrets: Array(requires["secrets"]).map { |s| s["name"] },
        triggers: Array(definition["triggers"]).map { |t| { kind: t["kind"], workflow: t["workflow"] } },
        files: Array(definition["assets"]).map { |a| { name: a["name"], size: package.files[a["path"]].to_s.bytesize } },
        integrations: Array(requires["integrations"]),
        repositories: Array(requires["repositories"]).map { |r| r["key"] }
      }
    end

    private

    def company? = @owner.is_a?(Company)
    def owner_kind = company? ? "company" : "agency"
    def row_namespace = company? ? CatalogTemplate.company_namespace(@owner) : CatalogTemplate.agency_namespace(@owner)
    def package_namespace = "#{owner_kind}-#{@owner.slug.downcase.gsub(/[^a-z0-9]+/, '-').squeeze('-').delete_prefix('-').delete_suffix('-')}"

    def owned_rows
      company? ? CatalogTemplate.where(company_id: @owner.id) : CatalogTemplate.where(agency_id: @owner.id)
    end

    def audience
      if company?
        "Everyone in #{@owner.name} will see this template and can install it, with the files listed."
      else
        "#{@owner.name}'s staff will see this template and can install it in the agency's clients, with the files listed."
      end
    end

    def authorize!
      raise Error, "Name the template" if @name.blank?
      raise Error, "Choose what goes into the template" if nothing_chosen?
      check_owner!
      return if @user.nil?

      raise NotAllowed, "#{@project.name} is archived" unless @project.state.to_s == "active"

      context = ProjectContext.new(@user, {}, project: @project)
      raise NotAllowed, "You cannot change #{@project.name}" unless Web::Company::Projects::WorkflowsPolicy.new(context, nil).update?
      return if company?
      raise NotAllowed, "Only an admin of #{@owner.name} publishes into its catalog" unless @owner.admin?(@user)
    end

    def check_owner!
      if company?
        raise NotAllowed, "#{@project.name} is not a project of #{@owner.name}" unless @project.company_id == @owner.id
      else
        allowed = @owner.client?(@project.company) || @owner.own_companies.exists?(id: @project.company_id)
        raise NotAllowed, "#{@project.name} is not in a client or a workspace of #{@owner.name}" unless allowed
      end
    end

    def nothing_chosen?
      !@selection["whole_project"] && !@selection["include_board"] && ID_KEYS.all? { |key| @selection[key].empty? }
    end

    # The template the publish writes: the one named, the one of the same name from the
    # same source, or a new row. Another source never takes over a name.
    def target_row
      if @template
        raise NotAllowed, "This template is not in #{@owner.name}'s catalog" unless owned_rows.exists?(id: @template.id)
        legacy = @template.source_project_id.nil? && @template.source_selection.blank?
        if !legacy && @template.source_project_id != @project.id
          raise NotAllowed, "A new version comes from the template's own source: #{@template.source_project&.name || 'a deleted project'}"
        end

        check_source_present!
        return @template
      end

      existing = owned_rows.where("lower(name) = ?", @name.downcase).first
      return owned_rows.new(slug: free_slug, namespace: row_namespace) unless existing
      return existing if existing.revoked?
      # A row published before sources were recorded takes the first source that publishes it again.
      legacy = existing.source_project_id.nil? && existing.source_selection.blank?
      if legacy || (existing.source_project_id == @project.id && existing.source_selection == @selection)
        check_source_present!
        return existing
      end

      raise Error, "A template named #{existing.name} already exists in this catalog"
    end

    # Archived workflows drop out of the exporter's scope silently; a new version must not.
    def check_source_present!
      missing = @selection["workflow_ids"] - @project.workflows.active.not_drafts.where(id: @selection["workflow_ids"]).pluck(:id)
      raise NotAllowed, "A workflow of this template was archived or deleted; restore it to publish a new version" if missing.any?
    end

    def free_slug
      base = @name.tr("_", " ").parameterize.presence || "template"
      taken = CatalogTemplate.where(namespace: row_namespace).where("slug = ? OR slug LIKE ?", base, "#{base}-%").pluck(:slug)
      return base unless taken.include?(base)

      n = 2
      n += 1 while taken.include?("#{base}-#{n}")
      "#{base}-#{n}"
    end

    def exporter_selection
      whole = @selection["whole_project"]
      ids = ID_KEYS.to_h { |key| [ key.to_sym, @selection[key] ] }
      ids.merge(workflow_ids: whole ? nil : @selection["workflow_ids"], include_board: whole || @selection["include_board"])
    end

    def normalize(selection)
      raw = selection.to_h.stringify_keys
      normalized = ID_KEYS.to_h { |key| [ key, Array(raw[key]).map(&:to_i).uniq.sort ] }
      normalized["include_board"] = ActiveModel::Type::Boolean.new.cast(raw["include_board"]) || false
      normalized["whole_project"] = ActiveModel::Type::Boolean.new.cast(raw["whole_project"]) || false
      normalized
    end
  end
end
