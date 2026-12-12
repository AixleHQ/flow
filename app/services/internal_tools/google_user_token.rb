# frozen_string_literal: true

module InternalTools
  # Platform tool: a Google access token of the person this session runs for, for their own
  # mail, calendar and meetings (docs/design/google-personal-connections.md §6). The platform
  # provides the token; a workflow's instructions decide what to do with it.
  class GoogleUserToken < Base
    include Concerns::GoogleUserTokenContext

    tool do
      display_name "Google as me"
      description "Get a Google access token of the person this session runs for, to read their mail, calendar " \
                  "and meetings (and, if they granted it, draft mail or edit events) through Google's APIs. The " \
                  "answer lists the permissions (`scopes`) the token carries and the account. It works only when " \
                  "the person connected their Google account under Connected accounts and allowed agents to use " \
                  "it in their own tasks in this project. Use the token in place and never print it."
      tags :google_identity
      availability ->(ctx) { ctx.project.present? && GoogleWorkspace.personal_connections?(ctx.project.company) }
      unavailable_message Concerns::GoogleUserTokenContext::UNAVAILABLE
      read_only true
      destructive false
      idempotent false
      open_world true
    end

    def execute
      issue_google_token(user: session_user)
    end
  end
end
