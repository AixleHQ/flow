# frozen_string_literal: true

module Api
  module V1
    module Projects
      # The chat channels connected to the project's company, which its chat
      # triggers can listen to and its workflows can post to; with
      # `integration_id`, only those in that install's workspace.
      class ChatChannelsController < ApplicationController
        def index
          integration = Chat::ChannelAccess.installs(current_project).find(params[:integration_id]) if params[:integration_id].present?
          rows = Chat::ChannelAccess.channels(current_project, provider: params[:provider].presence, integration: integration)
                                    .includes(:chat_workspace, chat_channel_connections: :requested_by)
          render json: { channels: rows.map { |row| channel_json(row) } }
        end

        def destroy
          conversation = Chat::ChannelAccess.channels(current_project).find(params[:id])
          Chat::ChannelDisconnect.call(conversation, project: current_project)
          head :no_content
        end

        private

        def channel_json(row)
          connection = row.chat_channel_connections
                          .select { |c| c.company_id == current_project.company_id && (c.project_id.nil? || c.project_id == current_project.id) }
                          .min_by { |c| c.project_id ? 0 : 1 }
          Chat::ChannelAccess.describe(row).merge(
            connected_at: connection&.created_at&.iso8601,
            requested_by: connection&.requested_by&.name,
            posted_by: connection&.posted_by_name,
            confirmation_url: connection&.confirmation_url
          )
        end
      end
    end
  end
end
