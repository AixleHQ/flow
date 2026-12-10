# frozen_string_literal: true

module PersonalTools
  class GetTemplate < Base
    tool do
      display_name "Get Template"
      description "Read a catalog template in full: what it creates, the inputs it asks for, and what it " \
                  "leaves to set up afterwards (secrets, integrations, repositories). Pass its version and " \
                  "commit_sha to install_template so the install refuses if the template changed meanwhile."
      audience :user
      tags :templates
      read_only
      returns SearchTemplateCatalog::TEMPLATE.merge(
        readme: :string?, setup: :string?,
        inputs: [ { key: :string, label: :string, description: optional(:string), type: :string,
                    options: optional([ :string ]), default: optional(:any), required: optional(:boolean) } ],
        contents: {
          agents: [ :string ],
          skills: [ { name: :string, from_registry: :boolean } ],
          tools: [ { name: :string, platform: :boolean, image: :string? } ],
          mcp_servers: [ { name: :string, connector: :boolean, built_in: :boolean } ],
          assets: [ :string ],
          workflows: [ { name: :string, steps: [ :string ] } ],
          triggers: [ :object ],
          variables: [ :string ]
        },
        board_columns: [ :string ], revoked: :boolean, revocation_reason: :string?, runs_third_party_images: :boolean
      )
      param :template, type: :string, description: "Template identifier, namespace/slug (see search_template_catalog).",
                       required: true
    end

    def execute
      template = CatalogTemplate.find_by_identifier(params[:template])
      return error("Template '#{params[:template]}' is not in the catalog") unless template

      success(Templates::Presenter.detail(template))
    end
  end
end
