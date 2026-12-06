# frozen_string_literal: true

module GoogleAccess
  # What a workflow step's container needs to use its Google roles
  # (docs/design/google-integration.md §6.2, §6.5): the vending env, shared with AWS roles,
  # and the `aixle-google-token` helper.
  module SessionSetup
    HELPER_NAME = "aixle-google-token"
    HELPER = CloudRoleHelpers.path(HELPER_NAME)

    module_function

    def roles(session)
      return [] if session.project.nil?

      ids = SessionConfigResolver.new(session).resolve_google_role_ids
      return [] if ids.empty?

      GoogleRole.for_project(session.project).where(id: ids).includes(:integration).order(:name)
                .select { |role| role.integration.active? }
    end

    # The same variables and key as AWS roles: one endpoint serves both, and a step with
    # both gets the same values from either.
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
