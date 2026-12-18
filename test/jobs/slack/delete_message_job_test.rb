# frozen_string_literal: true

require "test_helper"

class Slack::DeleteMessageJobTest < ActiveJob::TestCase
  setup do
    @slack = stub_slack_client!
    @integration = create(:integration, provider: :slack, status: :active)
    @integration.update!(credentials_data: { "bot_token" => "xoxb-1" })
  end

  test "deletes the message with the install's bot token" do
    Slack::DeleteMessageJob.perform_now(@integration, "C1", "1.1")

    assert_equal [ "xoxb-1", "C1", "1.1" ], @slack.deleted_messages.sole.values_at(:token, :channel, :ts)
  end

  test "a Slack that does not answer or is rate limited is tried again later" do
    [ Slack::Client::Unreachable.new, Slack::Client::RateLimited.new(30) ].each do |error|
      @slack.delete_error = error

      assert_enqueued_with(job: Slack::DeleteMessageJob, args: [ @integration, "C1", "1.1" ]) do
        Slack::DeleteMessageJob.perform_now(@integration, "C1", "1.1")
      end
    end
  end

  test "a deletion Slack refuses is dropped" do
    @slack.delete_error = Slack::Client::Error.new("message_not_found")

    Slack::DeleteMessageJob.perform_now(@integration, "C1", "1.1")

    assert_no_enqueued_jobs
    assert_empty @slack.deleted_messages
  end
end
