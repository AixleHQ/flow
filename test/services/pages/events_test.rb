# frozen_string_literal: true

require "test_helper"

module Pages
  class EventsTest < ActiveSupport::TestCase
    include ActionCable::TestHelper

    test "a new message tells the open pages how many wait and what the agent is doing" do
      page = create(:page, :published, chat_enabled: true)
      message = create(:page_message, page: page, state: "queued", body: "Why?")

      Events.message(message)

      sent = JSON.parse(broadcasts(Events.channel(page)).last)
      assert_equal [ "message", "Why?", 1, "starting" ],
                   [ sent["type"], sent.dig("message", "body"), sent["waiting"], sent["status"] ]
    end
  end
end
