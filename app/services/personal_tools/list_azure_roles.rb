# frozen_string_literal: true

module PersonalTools
  # The ids `azure_role_ids` / `base_azure_role_ids` take (docs/design/cloud-access-integration.md
  # §4.3). Nothing secret: a role names an Entra identity by its public IDs.
  class ListAzureRoles < Base
    tool do
      display_name "List Azure Roles"
      description "List the Azure roles of a project's Cloud access (OIDC) integration: the ids a workflow " \
                  "or a step attaches with azure_role_ids / base_azure_role_ids. Each role is an Entra " \
                  "identity (tenant and client id) the step acts as through `aixle-azure-token --role <name>`. " \
                  "Says whether the integration is connected. Roles are added on the project's Integrations " \
                  "page, not here."
      audience :user
      tags :resources
      read_only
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

      integration.azure_roles.order(:name).map do |role|
        { id: role.id, name: role.name, kind: role.kind, tenant_id: role.tenant_id, client_id: role.client_id,
          subscription_id: role.subscription_id, subject: role.subject, allow_drafts: role.allow_drafts,
          token_lifetime_seconds: role.token_lifetime_seconds }
      end
    end
  end
end
