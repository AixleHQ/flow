# frozen_string_literal: true

require "test_helper"

class StepResourceTest < ActiveSupport::TestCase
  test "an output spec stored without a name is served with an empty one" do
    step = create(:step, output_asset_specs: [ { name_pattern: "report-.*", required: true }, { name: "dist.md" } ])

    assert_nil step.reload.output_asset_specs.first["name"]
    assert_equal [ { "name" => "", "namePattern" => "report-.*", "required" => true }, { "name" => "dist.md" } ],
                 StepResource.new(step).to_h["outputAssetSpecs"].map(&:stringify_keys)
  end
end
