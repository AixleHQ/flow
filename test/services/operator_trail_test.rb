# frozen_string_literal: true

require "test_helper"

class OperatorTrailTest < ActiveSupport::TestCase
  test "a deleted record is kept as what it held, its secrets masked" do
    item = create(:config_item)
    name = item.name

    changes = OperatorTrail.changes_of(item.destroy)

    assert_equal [ name, nil ], changes["name"]
    assert_equal "[FILTERED]", changes["encrypted_value"]
  end

  test "long text is cut and an uploaded file is named, not stored" do
    logo = ActionDispatch::Http::UploadedFile.new(tempfile: Tempfile.new, filename: "logo.png")

    scrubbed = OperatorTrail.scrub("company" => { "notes" => "a" * 5_000, "logo" => logo })

    assert_equal OperatorTrail::LONGEST_TEXT, scrubbed.dig("company", "notes").length
    assert_equal "file logo.png", scrubbed.dig("company", "logo")
  end
end
