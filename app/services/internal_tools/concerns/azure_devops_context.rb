# frozen_string_literal: true

module InternalTools
  module Concerns
    # Target resolution and authorization for every Azure DevOps tool call.
    #
    # `requires_integration :azure_devops` only answers "is some Azure
    # connection present in this project" — it is an availability predicate, and
    # MCP's readOnlyHint/destructiveHint annotations are display hints the spec
    # itself calls untrusted. Neither decides whether THIS call may touch THIS
    # repository or build. That is decided here, in the order the design
    # sets out:
    #
    #   1. an authorized, active project session
    #   2. repository tools: the local id must be in session.repositories
    #   3. build tools: an EXPLICIT integration_id, the connection of a repository attached to the session — never "the first Azure
    #      connection in the project", which would silently pick a target
    #   4. the connection, its installation binding and its capability profile
    #   5. every fetched entity re-checked against that scope before it is
    #      returned or mutated
    module AzureDevopsContext
      extend ActiveSupport::Concern

      private

      # Repository-scoped tools derive the integration FROM the repository, so a
      # caller cannot pair someone else's repository with a connection they do
      # have access to.
      def resolve_repository!
        id = params[:repository_id]
        raise AzureDevops::ValidationFailed, "repository_id is required" if id.blank?

        repository = session&.repositories&.find_by(id: id)
        raise AzureDevops::NotAuthorized, "Repository #{id} is not attached to this session" if repository.nil?
        unless repository.azure_devops?
          raise AzureDevops::ValidationFailed, "Repository #{id} is not an Azure DevOps repository"
        end

        integration = repository.integration
        verify_project_ownership!(integration)
        [ repository, integration ]
      end

      # Builds belong to an Azure project, not to a repository, so there is
      # nothing to derive the connection from. Requiring the id is the point:
      # defaulting would make "which project's pipeline did the agent read"
      # depend on row order.
      def resolve_integration!
        id = params[:integration_id]
        if id.blank?
          raise AzureDevops::ValidationFailed,
                "integration_id is required — call azure_devops_list_connections to see the eligible connections"
        end

        integration = TenantScope.owned(Integration, project: session&.project).find_by(id: id)
        raise AzureDevops::NotAuthorized, "No such Azure DevOps connection" if integration.nil? || !integration.azure_devops?

        verify_project_ownership!(integration)
        unless session.integrations.exists?(integration.id)
          raise AzureDevops::NotAuthorized, "Azure DevOps connection #{integration.id} has no repository attached to this " \
                                            "session. #{attached_connections_hint}"
        end

        integration
      end

      def attached_connections_hint
        ids = eligible_integrations.pluck(:id)
        ids.any? ? "Connections here: #{ids.join(', ')}." : "No Azure DevOps repository is attached to this session."
      end

      # Which of the connection's Azure projects this call is for.
      #
      # A connection can cover several, and the ids are visible to anyone who
      # can read the organization, so naming one is not authority to reach it —
      # CredentialProvider checks membership again when it resolves. Defaulting
      # is allowed only where there is exactly one project to mean: with more
      # than one, "the first" would make which project an agent just filed a bug
      # in depend on row order.
      def resolve_project_id!(integration)
        requested = params[:azure_project_id].presence
        return requested if requested

        default = integration.azure_default_project_id
        return default if default

        raise AzureDevops::ValidationFailed,
              "azure_project_id is required — this connection covers " \
              "#{integration.azure_project_ids.size} Azure projects. " \
              "Call azure_devops_list_connections to see them."
      end

      # Tool attachment authorizes project-scoped Azure usage. A connection from
      # another project — or another company — is out of reach even when the
      # caller knows its id.
      def verify_project_ownership!(integration)
        return if integration.project_id == session&.project_id &&
                  integration.company_id == session&.project&.company_id

        raise AzureDevops::NotAuthorized, "That Azure DevOps connection belongs to another project"
      end

      # The connections of this session's own set (docs/design/session-integrations.md §5.3).
      def eligible_integrations
        return Integration.none if session.nil?

        session.integrations.where(provider: "azure_devops").active
      end

      # One place that turns an adapter error into a tool result, so every Azure
      # tool reports the same stable codes (§10) instead of a provider message.
      def azure_guard
        yield
      rescue AzureDevops::Error => e
        error(e.to_h.to_json)
      end
    end
  end
end
