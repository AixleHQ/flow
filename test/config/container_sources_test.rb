# frozen_string_literal: true

require "test_helper"

class ContainerSourcesTest < ActiveSupport::TestCase
  test "without a sessions domain the source is the shared base" do
    assert_equal "https://flow.example.com", ContainerSources.for("https://flow.example.com", sessions_domain: "")
  end

  test "with a sessions domain the source is every session's host, on the base's scheme and port" do
    assert_equal "https://*.sandbox.example.net", ContainerSources.for("https://flow.example.com", sessions_domain: "sandbox.example.net")
    assert_equal "ws://*.sessions.localhost:8081", ContainerSources.for("ws://localhost:8081", sessions_domain: "sessions.localhost")
  end
end
