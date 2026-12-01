# frozen_string_literal: true

require "test_helper"

class Activities::EmailTriggers::SweepActivityTest < ActiveSupport::TestCase
  include TemporalActivityHelper

  test "the journal past ninety days goes, with the raw messages the app stored itself" do
    company = create(:company)
    inbox = create(:email_inbox, project: create(:project, company: company, owner: create(:user, company: company)))
    stored = EmailTriggers::RawStore.store("From: ada@example.com\r\n\r\nold")
    old = create(:email_message, email_inbox: inbox, raw_location: stored, created_at: 91.days.ago)
    from_ses = create(:email_message, email_inbox: inbox, created_at: 91.days.ago,
                                      raw_location: { "storage" => "s3", "bucket" => "inbound-email-test", "key" => "inbound/x" })
    recent = create(:email_message, email_inbox: inbox, created_at: 89.days.ago)

    result = run_activity(Activities::EmailTriggers::SweepActivity.new)

    assert_equal({ deleted: 2 }, result)
    assert_equal [ recent.id ], EmailMessage.pluck(:id)
    assert_raises(EmailTriggers::RawStore::Error) { EmailTriggers::RawStore.read(stored) }
    assert_not EmailMessage.exists?(old.id) || EmailMessage.exists?(from_ses.id)
  end
end
