# frozen_string_literal: true

module ContextBuilders
  # Tells a workflow step which Google roles it has and how to get a token for one
  # (docs/design/google-integration.md §6.2, §6.3). Names, not tokens: each call fetches a
  # short-lived one, so nothing secret appears here.
  class GoogleRoles < Base
    def applicable?
      roles.any?
    end

    def build
      [ section(tag: "google-roles", priority: :important, content: content) ]
    end

    private

    def roles
      @roles ||= GoogleAccess::SessionSetup.roles(session)
    end

    def content
      helper = GoogleAccess::SessionSetup::HELPER
      example = roles.first.name
      lines = [ "## Google access" ]
      lines << ""
      lines << "This step can call Google APIs as the accounts below. `#{helper} --role <name>` prints an " \
               "access token that lasts at most an hour; there is no key file to look for or to ask for."
      lines << ""
      lines << "| Role | Acts as | Scopes |"
      lines << "|---|---|---|"
      roles.each do |role|
        scopes = role.scopes.map { |scope| "`#{scope.delete_prefix(GoogleRole::SCOPE_PREFIX)}`" }.join(", ")
        lines << "| `#{role.name}` | service account `#{role.account_email}` | #{scopes} |"
      end
      lines << ""
      lines << "Pass the token as a bearer: " \
               "`curl -H \"Authorization: Bearer $(#{helper} --role #{example})\" https://…`, or " \
               "`#{helper} --role #{example} > /tmp/google-token` and " \
               "`gcloud --access-token-file=/tmp/google-token …`. `--json` prints the whole answer " \
               "with `expires_in`. In Python, `google.oauth2.credentials.Credentials(token=…)` wraps it."
      lines << ""
      lines << "A service account is its own account, not a person: it reads what was shared with it, " \
               "has no Drive storage of its own (create files in a Shared drive), and cannot invite " \
               "attendees or add Meet links. If the helper fails, its message says what the role's owner " \
               "must change; report it rather than retrying. Use only what the task needs: everything " \
               "this role can read may end up in what you write back."
      lines.join("\n")
    end
  end
end
