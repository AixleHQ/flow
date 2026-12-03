# frozen_string_literal: true

module Chat
  # Removes a channel from a project: its triggers there switch off and lose
  # the channel, and the channel is told who left (decision 19 of
  # docs/design/shared-chat-workspaces.md). The project's own connection goes
  # first; a company-wide one is removed only when the project has no connection
  # of its own, and then every project loses the channel.
  module ChannelDisconnect
    module_function

    def call(conversation, project:)
      company = project.company
      connection = ChatChannelConnection.serving_project(project)
                                        .where(chat_conversation_id: conversation.id)
                                        .order(Arel.sql("project_id NULLS LAST")).first!
      scope = connection.project_id ? [ connection.project_id ] : Project.where(company_id: company.id).select(:id)
      ChatChannelConnection.transaction do
        TriggerBinding.release_chat_channels!(
          TriggerBinding.where(chat_conversation_id: conversation.id, project_id: scope)
        )
        connection.destroy!
      end
      AnnounceDisconnectJob.perform_later(conversation.id, company.name)
    end
  end
end
