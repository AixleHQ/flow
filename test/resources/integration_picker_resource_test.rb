# frozen_string_literal: true

require "test_helper"

class IntegrationPickerResourceTest < ActiveSupport::TestCase
  test "a Coder integration names its machine prefix, and an older one without a prefix has none" do
    with_prefix = create(:integration, :coder)
    with_prefix.update!(settings: with_prefix.settings.merge("machine_prefix" => "qa-runner"))
    without_prefix = create(:integration, :coder)

    assert_equal "qa-runner", IntegrationPickerResource.new(with_prefix).to_h["machinePrefix"]
    assert_nil IntegrationPickerResource.new(without_prefix).to_h["machinePrefix"]
  end

  test "an integration of another provider has no machine prefix" do
    assert_nil IntegrationPickerResource.new(create(:integration)).to_h["machinePrefix"]
  end
end
