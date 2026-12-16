# frozen_string_literal: true

require "test_helper"

class Companies::PurgeTest < ActiveSupport::TestCase
  def pending(due_at)
    company = create(:company)
    company.schedule_deletion
    company.save!
    company.update_columns(deletion_due_at: due_at)
    company
  end

  test "deletes the companies whose time is up and keeps those still waiting" do
    due = pending(1.minute.ago)
    waiting = pending(1.day.from_now)
    active = create(:company)

    result = Companies::Purge.call

    assert_equal [ due.id ], result.purged
    assert_empty result.held
    assert_not Company.exists?(due.id)
    assert Company.exists?(waiting.id)
    assert Company.exists?(active.id)
  end

  test "keeps a company that started paying while it waited, and tries it again next time" do
    company = pending(1.minute.ago)
    company.update_columns(first_paid_at: 1.day.ago)

    result = Companies::Purge.call

    assert_equal [ company.id ], result.held
    assert_empty result.purged
    assert_equal "pending_deletion", company.reload.state
  end

  test "keeps a company whose sessions are still being torn down" do
    company = pending(1.minute.ago)
    user = create(:user, :admin, company: company)
    project = create(:project, company: company, owner: user)
    with_company_limit(company, 1)
    SessionAdmissionService.enqueue!(create(:terminal_session, :agent_session, user: user, project: project))

    result = Companies::Purge.call

    assert_equal [ company.id ], result.held
    assert Company.exists?(company.id)
  end
end
