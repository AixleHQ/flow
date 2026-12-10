# frozen_string_literal: true

module PersonalTools
  # The ids `google_role_ids` / `base_google_role_ids` take
  # (docs/design/google-integration.md §7.2). Nothing secret: a role names an account.
  class ListGoogleRoles < Base
    tool do
      display_name "List Google Roles"
      description "List the roles of a project's Cloud access (OIDC) integration: the ids a workflow " \
                  "or a step attaches with google_role_ids / base_google_role_ids. Each role is a Google " \
                  "account the step acts as through `aixle-google-token --role <name>`, with its scopes. " \
                  "Says whether the integration is connected. Roles are added on the project's " \
                  "Integrations page, not here."
      audience :user
      tags :resources
      read_only
      returns project_id: :integer, connected: :boolean, issuer_url: :string?,
              roles: [ "ToolOutputs::GoogleRoleResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::CloudAccessPolicy, project: project)
      integration = Integration.find_by(project: project, provider: "cloud_access")
      success(project_id: project.id, connected: integration&.active? || false,
              issuer_url: integration && OidcIssuer.integration_url(integration), roles: roles(integration))
    end

    private

    def roles(integration)
      return [] if integration.nil?

      ToolOutputs::GoogleRoleResource.new(integration.google_roles.order(:name)).to_h
    end
  end
end
