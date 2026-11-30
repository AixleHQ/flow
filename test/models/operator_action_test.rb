# frozen_string_literal: true

require "test_helper"

class OperatorActionTest < ActiveSupport::TestCase
  test "a recorded action can be neither changed nor deleted" do
    action = create(:operator_action)

    assert_raises(ActiveRecord::ReadOnlyRecord) { action.update!(status: 500) }
    assert_raises(ActiveRecord::ReadOnlyRecord) { action.destroy! }
  end

  test "an action on no particular record reads as the page it was" do
    action = build(:operator_action, endpoint: "admin/catalog_syncs#create", subject_label: nil)

    assert_equal "Created catalog syncs", action.summary
  end
end
