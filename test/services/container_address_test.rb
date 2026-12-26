# frozen_string_literal: true

require "test_helper"

class ContainerAddressTest < ActiveSupport::TestCase
  setup do
    Settings.stubs(:domain).returns("flow.example.com")
    Settings.traefik.stubs(:http_base).returns("https://flow.example.com")
    Settings.traefik.stubs(:ws_base).returns("wss://flow.example.com")
    Settings.traefik.stubs(:sessions_domain).returns("")
  end

  test "without a sessions domain every session answers on the shared base" do
    assert_equal "https://flow.example.com", ContainerAddress.http_base("abc123")
    assert_equal "wss://flow.example.com", ContainerAddress.ws_base("abc123")
    assert_equal "flow.example.com", ContainerAddress.host("abc123")
    assert_not ContainerAddress.separate_host?
    assert ContainerAddress.served_on?("anything.example.com", "abc123")
  end

  test "a shared base on another host than the app is still a separate host" do
    Settings.traefik.stubs(:http_base).returns("https://t.example.net")

    assert ContainerAddress.separate_host?
    assert_not ContainerAddress.per_session?
  end

  test "with a sessions domain each session answers on a host of its own" do
    Settings.traefik.stubs(:sessions_domain).returns("sandbox.example.net")

    assert_equal "https://abc123.sandbox.example.net", ContainerAddress.http_base("abc123")
    assert_equal "wss://abc123.sandbox.example.net", ContainerAddress.ws_base("abc123")
    assert_equal "abc123.sandbox.example.net", ContainerAddress.host("abc123")
    assert ContainerAddress.separate_host?
  end

  test "the scheme and port of the base are kept" do
    Settings.traefik.stubs(:http_base).returns("http://localhost:8081")
    Settings.traefik.stubs(:sessions_domain).returns("sessions.localhost")

    assert_equal "http://abc123.sessions.localhost:8081", ContainerAddress.http_base("abc123")
  end

  test "with a sessions domain a session is served on its own host only" do
    Settings.traefik.stubs(:sessions_domain).returns("sandbox.example.net")

    assert ContainerAddress.served_on?("abc123.sandbox.example.net", "abc123")
    assert ContainerAddress.served_on?("ABC123.sandbox.example.net:8081", "abc123")
    assert_not ContainerAddress.served_on?("flow.example.com", "abc123")
    assert_not ContainerAddress.served_on?("def456.sandbox.example.net", "abc123")
    assert_not ContainerAddress.served_on?(nil, "abc123")
  end
end
