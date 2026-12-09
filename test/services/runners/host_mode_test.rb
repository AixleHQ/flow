# frozen_string_literal: true

require "test_helper"

class Runners::HostModeTest < ActiveSupport::TestCase
  test "no runner is installed for host sessions before row 20f" do
    assert_not Runners::HostMode.install?(build(:runner))
  end
end
