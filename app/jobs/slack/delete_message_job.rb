# frozen_string_literal: true

module Slack
  # Takes back a message the bot posted, for a request that must answer Slack within
  # its three seconds and cannot wait for the deletion.
  class DeleteMessageJob < ApplicationJob
    queue_as :default

    retry_on Slack::Client::Unreachable, Slack::Client::RateLimited, wait: :polynomially_longer, attempts: 5
    discard_on(Slack::Client::Error) do |_job, error|
      Rails.logger.warn("[Slack::DeleteMessageJob] could not delete the message: #{error.message}")
    end

    def perform(integration, channel, ts)
      Slack::Client.delete_message(token: integration.credentials_data["bot_token"], channel: channel, ts: ts)
    end
  end
end
