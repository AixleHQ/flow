# frozen_string_literal: true

require "test_helper"

# Runners::Infrastructure::Gateway::Release: the platform's runner pins, the `runners.release` block of
# config/settings.yml read as Settings.runners.release
# (docs/design/agent-runtimes/DESIGN.md §14.2, §14.4).
class Runners::Infrastructure::Gateway::ReleaseTest < ActiveSupport::TestCase
  AMD64 = "a" * 64
  ARM64 = "b" * 64
  PINS = {
    "protocol_supported" => [ 1 ], "min_version" => "1.2.0", "recommended_version" => "1.5.0",
    "download_url" => "https://github.com/AixleHQ/flow/releases/download/runner-v%{version}/aixle-runner-%{platform}",
    "binaries" => { "1.5.0" => { "linux-amd64" => { "sha256" => AMD64 }, "linux-arm64" => { "sha256" => ARM64.upcase } } }
  }.freeze

  setup do
    @runner = create(:runner, :manual)
    @environment = registered_environment
  end

  def pin(overrides = {})
    Runners::Infrastructure::Gateway::Release.stubs(:pins).returns(Runners::Infrastructure::Gateway::Release.parse(PINS.merge(overrides)))
  end

  def registered_environment(arch: "amd64")
    create(:runner_environment, runner: @runner, os: "linux", arch: arch, runner_version: "1.4.0", protocol_version: "1")
  end

  # The digests of runner-v0.1.0's to runner-v0.7.2's checksums.txt
  # (https://github.com/AixleHQ/flow/releases/tag/runner-v0.1.0, …/runner-v0.2.0, …/runner-v0.7.2).
  RELEASED = {
    "0.1.0" => { "linux-amd64" => "55af0ecb22c70f52ca4213f7f310c6321ba0e1d175545f663c1c948107caad44",
                 "linux-arm64" => "e27d43e8d29ec520f5868b4394d66c9e95ea7476ffc3ee3d0a85e6b259527441" },
    "0.2.0" => { "linux-amd64" => "d60316a9f7e42b9b66c62bdd109ec54f2469e81416a123e16e8a8242bbf3fe68",
                 "linux-arm64" => "4ce66c64b9406e700ded79f29b4576d5b005907391f5d28efe2b241beb8fb4ee" },
    "0.3.0" => { "linux-amd64" => "9cc279d49f818d89acfe2cadf6f5e7e56a41b515561be5233a9580256557d9b4",
                 "linux-arm64" => "6b09a694c7d6e1e31c8b0066f3e718e1493ad17f81f971983e1ce890941c4e06" },
    "0.4.0" => { "linux-amd64" => "65895313361d6ef5bcd2553041fa67118e0a9325356af2e93ecc31c8790f20bf",
                 "linux-arm64" => "efcacfabdba63bc737ff04a7d0a0fb06b32cc4009c3fec425d2202b22f678464" },
    "0.4.1" => { "linux-amd64" => "d83bf098dcdaa878d757a3fe1998813c949e4d90368bf3c0384fe5c841cffc9f",
                 "linux-arm64" => "f43667d95d91c9960cac9b57525f3b280ab7cacc1138b173746b74002ed68366" },
    "0.5.0" => { "linux-amd64" => "4ab8fee180db440cec162f59ca0aad2fac55109a43b7d50cf42f7a5efb958c81",
                 "linux-arm64" => "57056f884f996cacce21ee0501cb5ccbd7efceca68f2fc269d99bdac0c3f87b2" },
    "0.6.0" => { "linux-amd64" => "9ca7aab8e25c2afbfb7688f2127a1ff1f8ef87d5aa553b0f46c1cc69da52df17",
                 "linux-arm64" => "4817b53e928718b119ca2daf40451935b2b8c4bb65ee4597176dcef549845c5b" },
    "0.6.1" => { "linux-amd64" => "3112acdad398821b5f453683df62b3cdd45f7c3ff650bd3756234461dd2d1c16",
                 "linux-arm64" => "94cc1f708b30bf53d2194bdcb41337509d8a123f83161d5b533785fae6365ef1" },
    "0.7.0" => { "linux-amd64" => "bbd3656c1207d81f17a2a5ca91bd9c693d328f07a9c11c3849d8a90ab9277f60",
                 "linux-arm64" => "f0b7f2881b234d91dd72ccf1ceab9a2e48ae3717677573cdbba7f72fc3d2876c" },
    "0.7.1" => { "linux-amd64" => "dca058a0b7edbd775a5c513c0c7a1a22fed812e9d1327ed1d0fb3b3821a87127",
                 "linux-arm64" => "99e8cfc3685a1f77b5ff642cd0a0bc2e83e39203c513a86c8d9d48f7ed81ccae" },
    "0.7.2" => { "linux-amd64" => "b9bea23e8888b87ddb509798d6bece3e48e3cc5afae790b7f9a91da4565ee547",
                 "linux-arm64" => "c332013e9362f417009f2d5eb24f32a11595cb7f1c90dc2343f02e51ecc4d8b4" }
  }.freeze

  test "the committed pins are config/settings.yml's runners.release block, read through Settings" do
    assert_equal({ "protocol_supported" => [ 1 ], "min_version" => nil, "recommended_version" => "0.7.2",
                   "download_url" => PINS["download_url"],
                   "binaries" => RELEASED.transform_values { |platforms| platforms.transform_values { |digest| { "sha256" => digest } } } },
                 Settings.runners.release.to_h.deep_stringify_keys)
    pins = Runners::Infrastructure::Gateway::Release.pins
    assert_equal [ 1 ], pins.protocol_supported
    assert_nil pins.min_version
    assert_equal Runners::Infrastructure::Gateway::Version.parse("0.7.2"), pins.recommended_version
    assert_equal RELEASED, pins.binaries
    assert_equal "https://github.com/AixleHQ/flow/releases/download/runner-v0.1.0/aixle-runner-linux-amd64",
                 Runners::Infrastructure::Gateway::Release.binary("0.1.0", "linux-amd64").url
  end

  test "a refusal's code goes in `code` from runner 0.8.0 on" do
    %w[0.8.0 0.8.0+build.1 0.8.1-rc.1 0.10.0 1.0.0].each do |version|
      assert Runners::Infrastructure::Gateway::Release.reads_refusal_code?(version), version
    end
    [ "0.7.2", "0.8.0-rc.1", "0.0.0-dev", "latest", "", nil ].each do |version|
      assert_not Runners::Infrastructure::Gateway::Release.reads_refusal_code?(version), version.inspect
    end
  end

  # config/initializers/runner_release.rb calls Runners::Infrastructure::Gateway::Release.pins once the
  # app is loaded, so an invalid block stops the boot with this error.
  test "an invalid runners.release block makes the pins raise InvalidPins" do
    settings = Config.load_files({ "runners" => { "release" => PINS.merge("min_version" => "1.2") } })
    Settings.stubs(:runners).returns(settings.runners)
    Runners::Infrastructure::Gateway::Release.reset!

    error = assert_raises(Runners::Infrastructure::Gateway::Release::InvalidPins) { Runners::Infrastructure::Gateway::Release.pins }
    assert_equal "config/settings.yml runners.release: min_version \"1.2\" is not a semantic version", error.message
  ensure
    Runners::Infrastructure::Gateway::Release.reset!
  end

  # The path a real pin takes, YAML to Settings, so dotted version keys and
  # the `<os>-<arch>` keys go through the Config gem's options and back.
  test "pinned binaries and a recommended version survive the Config gem" do
    settings = Config.load_files({ "runners" => { "release" => PINS.deep_dup } })
    Settings.stubs(:runners).returns(settings.runners)
    Runners::Infrastructure::Gateway::Release.reset!

    assert_equal Runners::Infrastructure::Gateway::Version.parse("1.5.0"), Runners::Infrastructure::Gateway::Release.pins.recommended_version
    binary = Runners::Infrastructure::Gateway::Release.binary("1.5.0", "linux-amd64")
    assert_equal AMD64, binary.sha256
    assert_equal "https://github.com/AixleHQ/flow/releases/download/runner-v1.5.0/aixle-runner-linux-amd64", binary.url
    assert_equal ARM64, Runners::Infrastructure::Gateway::Release.checksums("1.5.0").binaries["linux-arm64"]
    assert_equal Runners::Infrastructure::Gateway::Release::Offer.new(version: "1.5.0", sha256: AMD64),
                 Runners::Infrastructure::Gateway::Release.update_for(@environment, runner_version: "1.4.0")
  ensure
    Runners::Infrastructure::Gateway::Release.reset!
  end

  test "the parsed pins are kept until reset" do
    Runners::Infrastructure::Gateway::Release.reset!
    first = Runners::Infrastructure::Gateway::Release.pins

    assert_same first, Runners::Infrastructure::Gateway::Release.pins
    Runners::Infrastructure::Gateway::Release.reset!
    assert_not_same first, Runners::Infrastructure::Gateway::Release.pins
    assert_equal first, Runners::Infrastructure::Gateway::Release.pins
  end

  test "the pins parse into versions and lowercase digests" do
    pins = Runners::Infrastructure::Gateway::Release.parse(PINS)

    assert_equal Runners::Infrastructure::Gateway::Version.parse("1.2.0"), pins.min_version
    assert_equal Runners::Infrastructure::Gateway::Version.parse("1.5.0"), pins.recommended_version
    assert_equal({ "linux-amd64" => AMD64, "linux-arm64" => ARM64 }, pins.binaries["1.5.0"])
  end

  test "invalid pins are refused with the key that is wrong" do
    {
      { "protocol_supported" => [] } => "protocol_supported",
      { "protocol_supported" => [ 1, 2 ] } => "does not implement",
      { "protocol_supported" => [ "1" ] } => "protocol_supported",
      { "min_version" => "1.2" } => "min_version",
      { "recommended_version" => "v1.5.0" } => "recommended_version",
      { "min_version" => "1.6.0" } => "below min_version",
      { "recommended_version" => "1.6.0" } => "no pinned binaries",
      { "download_url" => "https://example.com/aixle-runner" } => "download_url",
      { "download_url" => "ftp://example.com/%{version}/%{platform}" } => "download_url",
      { "download_url" => "https://example.test/%{version}/%{platform}/%{unexpected}" } => "cannot be filled in",
      { "download_url" => "https://example.test/a%2Fb/%{version}/%{platform}" } => "cannot be filled in",
      { "download_url" => "https://example.test/%{version}/%{platform}/%" } => "cannot be filled in",
      { "binaries" => [] } => "binaries",
      { "binaries" => { "latest" => { "linux-amd64" => { "sha256" => AMD64 } } } } => "not a semantic version",
      { "binaries" => { "1.5.0" => {} } } => "map of platforms",
      { "binaries" => { "1.5.0" => { "darwin-arm64" => { "sha256" => AMD64 } } } } => "darwin-arm64",
      { "binaries" => { "1.5.0" => { "linux-amd64" => { "sha256" => "abc" } } } } => "sha256",
      { "binaries" => { "1.5.0" => { "linux-amd64" => { "sha256" => AMD64, "url" => "x" } } } } => "sha256",
      { "signing" => true } => "unknown keys"
    }.each do |overrides, message|
      error = assert_raises(Runners::Infrastructure::Gateway::Release::InvalidPins, overrides.inspect) { Runners::Infrastructure::Gateway::Release.parse(PINS.merge(overrides)) }
      assert_includes error.message, message, overrides.inspect
    end
  end

  test "the minimum and the protocol come from the pins" do
    pin

    assert Runners::Infrastructure::Gateway::Release.unsupported_version?("1.1.9")
    assert Runners::Infrastructure::Gateway::Release.unsupported_version?("1.2.0-rc.1")
    assert_not Runners::Infrastructure::Gateway::Release.unsupported_version?("1.2.0")
    assert_not Runners::Infrastructure::Gateway::Release.unsupported_version?("2.0.0")
    assert Runners::Infrastructure::Gateway::Release.protocol_supported?("1")
    [ "2", "1.0", "01", "", nil ].each { |value| assert_not Runners::Infrastructure::Gateway::Release.protocol_supported?(value), value.inspect }

    pin("min_version" => nil)
    assert_not Runners::Infrastructure::Gateway::Release.unsupported_version?("0.0.0-dev")
  end

  test "a pinned binary has the asset URL and the pinned digest; anything unpinned is nil" do
    pin

    binary = Runners::Infrastructure::Gateway::Release.binary("1.5.0", "linux-arm64")
    assert_equal "https://github.com/AixleHQ/flow/releases/download/runner-v1.5.0/aixle-runner-linux-arm64", binary.url
    assert_equal ARM64, binary.sha256
    assert_nil Runners::Infrastructure::Gateway::Release.binary("1.4.0", "linux-amd64")
    assert_nil Runners::Infrastructure::Gateway::Release.binary("1.5.0", "darwin-arm64")
    assert_equal({ "linux-amd64" => AMD64, "linux-arm64" => ARM64 }, Runners::Infrastructure::Gateway::Release.checksums("1.5.0").binaries)
    assert_nil Runners::Infrastructure::Gateway::Release.checksums("1.4.0")
  end

  test "an idle machine below the recommended version is offered its platform's binary" do
    pin

    offer = Runners::Infrastructure::Gateway::Release.update_for(@environment, runner_version: "1.4.0")
    assert_equal Runners::Infrastructure::Gateway::Release::Offer.new(version: "1.5.0", sha256: AMD64), offer
    arm = registered_environment(arch: "arm64")
    assert_equal ARM64, Runners::Infrastructure::Gateway::Release.update_for(arm, runner_version: "1.5.0-rc.1").sha256
  end

  test "no update at or above the recommended version, without a recommendation, or without the machine's binary" do
    pin
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(@environment, runner_version: "1.5.0")
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(@environment, runner_version: "1.6.0")
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(registered_environment(arch: "riscv64"), runner_version: "1.4.0")

    pin("recommended_version" => nil)
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(@environment, runner_version: "1.4.0")
  end

  test "no update while the machine holds a session or is not registered" do
    pin
    create(:runner_session, :holding, environment: @environment)
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(@environment.reload, runner_version: "1.4.0")

    @environment.update!(current_session_id: nil, state: "failed")
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(@environment, runner_version: "1.4.0")
  end

  test "no update for a machine or a runner that opted out" do
    pin
    @environment.update!(auto_update: false)
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(@environment, runner_version: "1.4.0")

    @environment.update!(auto_update: true)
    @runner.update!(config: { "auto_update" => false })
    assert_nil Runners::Infrastructure::Gateway::Release.update_for(@environment.reload, runner_version: "1.4.0")

    @runner.update!(config: { "auto_update" => true })
    assert_not_nil Runners::Infrastructure::Gateway::Release.update_for(@environment.reload, runner_version: "1.4.0")
  end
end
