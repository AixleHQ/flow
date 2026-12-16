# frozen_string_literal: true

require "test_helper"

class Activities::Tenants::PurgePendingDeletionActivityTest < ActiveSupport::TestCase
  test "deletes the companies whose time pending deletion is up" do
    company = create(:company)
    company.schedule_deletion
    company.save!
    company.update_columns(deletion_due_at: 1.minute.ago)

    result = run_activity(Activities::Tenants::PurgePendingDeletionActivity)

    assert_equal({ purged: 1, held: 0 }, result.symbolize_keys)
    assert_not Company.exists?(company.id)
  end
end
