# frozen_string_literal: true

module PersonalTools
  # Makes a template from resources of a project, for one of three catalogs
  # (docs/design/company-templates.md §5.3). The public catalog takes a pull request:
  # the tool hands the package back and stores nothing, since Flow holds no token for
  # the templates repository. A company's or an agency's catalog is written here, after
  # a preview the person has seen.
  class PublishTemplate < Base
    TARGETS = %w[community company agency].freeze

    tool do
      display_name "Publish Template"
      description "Make a template from a project's resources: the whole project, workflows, the boards, agents, " \
                  "skills, tools, MCP servers, files or variables. Everything they use comes along; what cannot " \
                  "be carried faithfully (a literal MCP header, an unpinned image) refuses the publish with the " \
                  "reason. `target` is required and has no default: call without it to list the catalogs this " \
                  "project can publish to, then ask the user which one — never choose for them. " \
                  "`community` returns the package for a pull request to #{Templates::RepositoryClient::REPOSITORY} " \
                  "and stores nothing. `company` and `agency` preview first: show the user the preview, then call " \
                  "again with `confirm` set to its digest to publish. Read skill://publish-template/SKILL.md first."
      audience :user
      tags :templates
      param :project_id, type: :integer, description: "Project the resources belong to.", required: true
      param :target, type: :string, enum: TARGETS,
                     description: "Catalog: community (public, by pull request), company (everyone in the project's " \
                                  "company), or agency (an agency's staff; give agency_id). Omit to list the choices."
      param :agency_id, type: :integer, description: "Agency, for target agency."
      param :name, type: :string, description: "Template name shown in the catalog."
      param :summary, type: :string, description: "One-sentence summary."
      param :whole_project, type: :boolean, description: "Every board, column and workflow of the project."
      param :workflow_ids, type: :array, items: { type: "integer" }, description: "Workflows, with what they use."
      param :include_board, type: :boolean,
                            description: "Every board with its columns, and the column triggers of the chosen workflows."
      param :agent_ids, type: :array, items: { type: "integer" }, description: "Agents, with their skills, tools and servers."
      param :skill_ids, type: :array, items: { type: "integer" }, description: "Skills."
      param :tool_ids, type: :array, items: { type: "integer" }, description: "Tools, with their files and variables."
      param :mcp_server_ids, type: :array, items: { type: "integer" }, description: "MCP servers."
      param :asset_ids, type: :array, items: { type: "integer" }, description: "Project files."
      param :config_item_ids, type: :array, items: { type: "integer" },
                              description: "Variables (with their values) and secrets (by name only)."
      param :namespace, type: :string,
                        description: "community only: publisher namespace from the repository's namespaces.yaml, " \
                                     "owned by the user (usually their GitHub login)."
      param :slug, type: :string, description: "community only: lowercase words joined by dashes."
      param :template, type: :string,
                       description: "company or agency: identifier of a template of that catalog to publish a new " \
                                    "version of. Its resources default to the ones it was published from."
      param :confirm, type: :string,
                      description: "company or agency: the digest of the preview the user saw. Omit to preview."
    end

    SELECTION_KEYS = %i[whole_project include_board workflow_ids agent_ids skill_ids tool_ids mcp_server_ids asset_ids
                        config_item_ids].freeze

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)

      case params[:target].to_s
      when "" then success(published: false, targets: targets(project),
                           next: "Ask the user which catalog this template is for, then call again with target.")
      when "community" then community(project)
      when "company" then into_catalog(project, project.company)
      when "agency" then into_catalog(project, agency!(project))
      else error("target must be one of: #{TARGETS.join(', ')}")
      end
    rescue Templates::Exporter::ExportError => e
      error("Export refused:\n- #{e.errors.join("\n- ")}")
    rescue Templates::Publisher::Error => e
      error(e.message)
    end

    private

    def targets(project)
      list = [ { target: "community", catalog: "Community templates",
                 who_sees: "Anyone, after the Flow maintainers merge the pull request" } ]
      list << { target: "company", catalog: "#{project.company.name} templates",
                who_sees: "Everyone in #{project.company.name}" }
      publishable_agencies(project).each do |agency|
        list << { target: "agency", agency_id: agency.id, catalog: "#{agency.name} templates",
                  who_sees: "#{agency.name}'s staff, who install it in the agency's clients" }
      end
      list
    end

    def publishable_agencies(project)
      Agency.where(id: AgencyMembership.active.where(user_id: user.id, role: "admin").select(:agency_id)).select do |agency|
        agency.client?(project.company) || agency.own_companies.exists?(id: project.company_id)
      end
    end

    def agency!(project)
      agency = publishable_agencies(project).find { |a| a.id == params[:agency_id].to_i }
      raise NotFoundError, "You cannot publish from this project into agency #{params[:agency_id]}" unless agency

      agency
    end

    def into_catalog(project, owner)
      template = existing_template(owner) if params[:template].present?
      publisher = Templates::Publisher.new(owner: owner, project: project, user: user, name: params[:name],
                                           summary: params[:summary], selection: selection, template: template)
      return published(publisher.publish!(confirm: params[:confirm].to_s)) if params[:confirm].present?

      preview = publisher.preview
      return error("Publish refused:\n- #{preview.errors.join("\n- ")}") unless preview.ok?

      success(published: false, preview: preview_payload(preview),
              next: "Show the user who will see it and what it contains, then call again with confirm: \"#{preview.digest}\".")
    end

    def existing_template(owner)
      namespace, slug = params[:template].to_s.split("/", 2)
      scope = owner.is_a?(Company) ? CatalogTemplate.of_company(owner) : CatalogTemplate.where(agency_id: owner.id)
      scope.find_by(namespace: namespace, slug: slug) or raise NotFoundError, "Template '#{params[:template]}' is not in #{owner.name}'s catalog"
    end

    def preview_payload(preview)
      {
        audience: preview.audience,
        name: preview.package.definition["name"],
        identifier: "#{preview.template.namespace}/#{preview.template.slug}",
        version: preview.package.definition["version"],
        contents: Templates::Publisher.summarize(preview.package),
        notes: preview.notes,
        digest: preview.digest
      }
    end

    def published(template)
      success(published: true, identifier: template.identifier, version: template.version, url: template_url(template))
    end

    def template_url(template)
      Rails.application.routes.url_helpers.template_url(template.namespace, template.slug,
                                                         host: Settings.domain, protocol: Settings.protocol)
    end

    def selection = params.to_h.symbolize_keys.slice(*SELECTION_KEYS)

    def community(project)
      %i[namespace slug name].each { |key| return error("community needs #{key}") if params[key].blank? }
      selected = selection
      return error("Choose what goes into the template") if selected.values.all?(&:blank?)

      result = Templates::Exporter.new(
        project: project, namespace: params[:namespace].to_s, slug: params[:slug].to_s, name: params[:name].to_s,
        summary: params[:summary], include_assets: true,
        workflow_ids: selected[:whole_project] ? nil : Array(selected[:workflow_ids]),
        include_board: selected[:whole_project] || selected[:include_board] == true,
        **selected.slice(:agent_ids, :skill_ids, :tool_ids, :mcp_server_ids, :asset_ids, :config_item_ids)
                  .transform_values { |ids| Array(ids) }
      ).call
      directory = "templates/#{params[:namespace]}/#{params[:slug]}"
      success(directory: directory, template_yaml: result.template_yaml,
              files: result.package.files.map { |path, bytes| file_entry(path, bytes) }, notes: result.notes,
              publish: publish_steps(directory))
    end

    # The guide carries the same steps, but an agent that only holds the tool result
    # would otherwise not know where the package goes.
    def publish_steps(directory)
      repository = Templates::RepositoryClient::REPOSITORY
      branch = Templates::RepositoryClient::BRANCH
      {
        repository: repository, branch: branch, directory: directory,
        steps: [
          "Fork #{repository} (or branch from #{branch} when the user can push to it).",
          "Check namespaces.yaml: the user's GitHub login must be in the owners of namespace " \
          "#{params[:namespace]}, or add a new entry for it in the same pull request.",
          "Write template.yaml from template_yaml and every entry of files under #{directory}/.",
          "Resolve every note, and write README.md (and SETUP.md when the template has requirements).",
          "Run bin/validate in the repository and fix what it reports.",
          "Commit, push, and open the pull request against #{branch}; give the user its URL."
        ]
      }
    end

    def file_entry(path, bytes)
      text = bytes.dup.force_encoding(Encoding::UTF_8)
      text.valid_encoding? ? { path: path, content: text } : { path: path, base64: Base64.strict_encode64(bytes) }
    end
  end
end
