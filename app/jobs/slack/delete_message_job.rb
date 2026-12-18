# frozen_string_literal: true

module Slack
  # Takes back a message the bot posted, for a request that must answer Slack within
  # its three seconds and cannot wait for the deletion.
  class DeleteMessageJob < ApplicationJob
    queue_as :default

    # Declared first because Active Job tries the handler declared last first: below
    # retry_on, it would catch Unreachable and RateLimited, its subclasses, and drop them.
    discard_on(Slack::Client::Error) do |_job, error|
      Rails.logger.warn("[Slack::DeleteMessageJob] could not delete the message: #{error.message}")
    end
    retry_on Slack::Client::Unreachable, Slack::Client::RateLimited, wait: :polynomially_longer, attempts: 5 do |_job, error|
      Rails.logger.warn("[Slack::DeleteMessageJob] gave up deleting the message: #{error.message}")
    end

    def perform(integration, channel, ts)
      Slack::Client.delete_message(token: integration.credentials_data["bot_token"], channel: channel, ts: ts)
    end
  end
end
