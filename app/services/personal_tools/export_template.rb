# frozen_string_literal: true

module PersonalTools
  # Packages a working project (or some of its workflows) as a catalog template
  # and hands it back to the caller. Read-only: nothing is stored server-side,
  # and publishing is the caller's own pull request (see the publish_template
  # prompt) — Flow holds no token for the templates repository.
  class ExportTemplate < Base
    tool do
      display_name "Export Template"
      description "Export a project, some of its workflows, or single agents and skills as a template package: " \
                  "template.yaml plus the files next to it. For an agent or skill template pass workflow_ids: [] " \
                  "and include_board: false with agent_ids / skill_ids. " \
                  "Secrets are exported by name only; variables with their values. Anything " \
                  "that cannot be carried faithfully (a literal MCP header, an unpinned image) aborts the export " \
                  "with the reason. Publishing is a pull request to the #{Templates::RepositoryClient::REPOSITORY} " \
                  "repository (branch #{Templates::RepositoryClient::BRANCH}), opened with the user's own GitHub " \
                  "access: the result's `publish` field names the repository, the directory and the steps, and " \
                  "`notes` lists what to make portable first. Write every file byte for byte — `content` is exact " \
                  "(add no trailing newline) and `base64` is decoded — or the skill snapshots fail their sha256."
      audience :user
      tags :templates
      read_only
      returns directory: :string, template_yaml: :string,
              files: [ { path: :string, content: optional(:string), base64: optional(:string) } ],
              notes: [ :string ],
              publish: { repository: :string, branch: :string, directory: :string, steps: [ :string ] }
      param :project_id, type: :integer, description: "Project id.", required: true
      param :namespace, type: :string,
                        description: "Publisher namespace registered in the templates repository's namespaces.yaml " \
                                     "(lowercase words joined by dashes). Usually the user's GitHub login.",
                        required: true
      param :slug, type: :string, description: "Template slug: lowercase words joined by dashes.", required: true
      param :name, type: :string, description: "Template name shown in the catalog.", required: true
      param :summary, type: :string, description: "One-sentence catalog summary."
      param :workflow_ids, type: :array, items: { type: "integer" },
                           description: "Only these workflows. Omit to export every workflow; [] for none."
      param :agent_ids, type: :array, items: { type: "integer" }, description: "Agents to export on their own."
      param :skill_ids, type: :array, items: { type: "integer" }, description: "Skills to export on their own."
      param :include_board, type: :boolean, description: "Export the board and its column triggers (default true)."
      param :include_assets, type: :boolean, description: "Export the project assets the workflows use (default false)."
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::WorkflowsPolicy, project: project)

      result = Templates::Exporter.new(
        project: project, namespace: params[:namespace].to_s, slug: params[:slug].to_s, name: params[:name].to_s,
        summary: params[:summary],
        workflow_ids: params.key?(:workflow_ids) ? Array(params[:workflow_ids]) : nil,
        agent_ids: Array(params[:agent_ids]), skill_ids: Array(params[:skill_ids]),
        include_board: params[:include_board] != false,
        include_assets: params[:include_assets] == true
      ).call
      directory = "templates/#{params[:namespace]}/#{params[:slug]}"
      success(directory: directory, template_yaml: result.template_yaml,
              files: result.package.files.map { |path, bytes| file_entry(path, bytes) }, notes: result.notes,
              publish: publish_steps(directory))
    rescue Templates::Exporter::ExportError => e
      error("Export refused:\n- #{e.errors.join("\n- ")}")
    end

    private

    # The publish_template prompt carries the same steps, but a prompt is
    # something the user invokes; an agent that only holds the tool result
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
