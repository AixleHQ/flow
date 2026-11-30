# frozen_string_literal: true

require "test_helper"

class Runners::Infrastructure::Gateway::PlatformTest < ActiveSupport::TestCase
  test "gateway_url is the platform's own canonical URL" do
    assert_equal "#{Settings.protocol}://#{Settings.domain}", Runners::Infrastructure::Gateway::Platform.gateway_url
  end

  test "binaries_for lists each pinned platform with the URL the platform serves it on and its digest" do
    pinned = Struct.new(:sha256).new("a" * 64)
    Runners::Infrastructure::Gateway::Release.stubs(:binary).returns(nil)
    Runners::Infrastructure::Gateway::Release.stubs(:binary).with("1.5.0", "linux-amd64").returns(pinned)

    binaries = Runners::Infrastructure::Gateway::Platform.binaries_for("1.5.0", "https://flow.example")

    assert_equal [ Runners::Infrastructure::Gateway::Platform::Binary.new(
      platform: "linux-amd64", sha256: "a" * 64, url: "https://flow.example/runner/v1/releases/1.5.0/linux-amd64"
    ) ], binaries
  end

  test "config carries the upload limit, and the tunnel only when it is offered" do
    Runners::Infrastructure::Gateway::ResultUploads.stubs(:limit).returns(1024)
    Runners::Infrastructure::Relay::TunnelTicket.stubs(:config).returns(nil)
    assert_equal({ "upload_max_bytes" => 1024 }, Runners::Infrastructure::Gateway::Platform.config)

    Runners::Infrastructure::Relay::TunnelTicket.stubs(:config).returns({ "url" => "wss://relay.example" })
    assert_equal({ "upload_max_bytes" => 1024, "tunnel" => { "url" => "wss://relay.example" } }, Runners::Infrastructure::Gateway::Platform.config)
  end
end
