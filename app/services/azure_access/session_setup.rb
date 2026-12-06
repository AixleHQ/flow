# frozen_string_literal: true

module AzureAccess
  # What a workflow step's container needs to use its Azure roles
  # (docs/design/cloud-access-integration.md §4.2): the vending env, shared with AWS and Google
  # roles, and the `aixle-azure-token` helper.
  module SessionSetup
    HELPER_NAME = "aixle-azure-token"
    HELPER = CloudRoleHelpers.path(HELPER_NAME)

    module_function

    def roles(session)
      return [] if session.project.nil?

      ids = SessionConfigResolver.new(session).resolve_azure_role_ids
      return [] if ids.empty?

      AzureRole.for_project(session.project).where(id: ids).includes(:integration).order(:name)
               .select { |role| role.integration.active? }
    end

    # The same variables and key as AWS and Google roles: one endpoint serves all three.
    def container_env(session, url:)
      return {} if url.blank? || roles(session).empty?

      { "AIXLE_CLOUD_CREDENTIALS_URL" => url, "AIXLE_CLOUD_KEY" => CloudAuth::SessionKey.generate(session) }
    end

    def install_helper!(runtime:, container_id:, session:, uid:)
      roles = roles(session)
      return nil if roles.empty?

      CloudRoleHelpers.install!(runtime: runtime, container_id: container_id, name: HELPER_NAME, uid: uid,
                                roles: roles)
    end
  end
end
