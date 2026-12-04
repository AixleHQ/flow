# frozen_string_literal: true

module ContextBuilders
  # Tells a workflow step which Azure roles it has and how to use one
  # (docs/design/cloud-access-integration.md §4.2). Names and public IDs, not credentials: each
  # call fetches a short-lived one, so nothing secret appears here.
  class AzureRoles < Base
    def applicable?
      roles.any?
    end

    def build
      [ section(tag: "azure-roles", priority: :important, content: content) ]
    end

    private

    def roles
      @roles ||= AzureAccess::SessionSetup.roles(session)
    end

    def content
      helper = AzureAccess::SessionSetup::HELPER
      example = roles.first.name
      lines = [ "## Azure access" ]
      lines << ""
      lines << "This step can reach Azure as the Entra identities below. There is no secret or certificate to " \
               "look for or to ask for: `#{helper}` gets a short-lived credential each time."
      lines << ""
      lines << "| Role | Tenant | Client ID | Subscription |"
      lines << "|---|---|---|---|"
      roles.each do |role|
        lines << "| `#{role.name}` | `#{role.tenant_id}` | `#{role.client_id}` | #{role.subscription_id ? "`#{role.subscription_id}`" : '—'} |"
      end
      lines << ""
      lines << "- REST: `curl -H \"Authorization: Bearer $(#{helper} --role #{example})\" " \
               "https://management.azure.com/…`. `--resource` picks the API the token is for: `arm` (default), " \
               "`graph`, `storage`, `keyvault` or a resource URI. `--json` adds `expires_in`."
      lines << "- Azure SDKs (`DefaultAzureCredential`), Terraform's azurerm provider and `az`: " \
               "`eval \"$(#{helper} --role #{example} --env)\"` sets the workload identity variables; its last " \
               "line is the `az login` command, if `az` is installed. Run it again when the role's lifetime runs out."
      lines << ""
      lines << "Never print a token or the assertion file. If the helper fails, its message says what the role's " \
               "owner must change; report it rather than retrying. Use only what the task needs: an Azure role can " \
               "be production access."
      lines.join("\n")
    end
  end
end
