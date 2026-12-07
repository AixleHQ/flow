# frozen_string_literal: true

require "test_helper"

class Runners::HostModeTest < ActiveSupport::TestCase
  test "no runner is installed for host sessions before row 20f" do
    assert_not Runners::HostMode.install?(build(:runner))
  end

  test "a runner hosts sessions from the minimum version, and a missing or malformed version does not" do
    assert Runners::HostMode.supported_by?("0.7.0")
    assert Runners::HostMode.supported_by?("1.0.0")
    assert Runners::HostMode.supported_by?(Runners::Infrastructure::Gateway::Version.parse("0.7.1"))
    assert_not Runners::HostMode.supported_by?("0.6.1")
    assert_not Runners::HostMode.supported_by?("0.7.0-rc.1")
    assert_not Runners::HostMode.supported_by?(nil)
    assert_not Runners::HostMode.supported_by?("latest")
  end
end
