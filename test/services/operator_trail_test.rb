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

  test "a record is filed under the company that owns it, a person under their only company" do
    member = create(:user, :employee)
    project = create(:project, company: member.company_memberships.sole.company, owner: member)
    asset = create(:asset, scope: project)
    in_two = create(:user, :employee)
    create(:company_membership, user: in_two, company: create(:company))

    assert_equal project.company_id, OperatorTrail.company_id_of(asset)
    assert_equal member.company_memberships.sole.company_id, OperatorTrail.company_id_of(member)
    assert_nil OperatorTrail.company_id_of(in_two)
    assert_nil OperatorTrail.company_id_of(nil)
  end

  test "long text is cut and an uploaded file is named, not stored" do
    logo = ActionDispatch::Http::UploadedFile.new(tempfile: Tempfile.new, filename: "logo.png")

    scrubbed = OperatorTrail.scrub("company" => { "notes" => "a" * 5_000, "logo" => logo })

    assert_equal OperatorTrail::LONGEST_TEXT, scrubbed.dig("company", "notes").length
    assert_equal "file logo.png", scrubbed.dig("company", "logo")
  end
end
