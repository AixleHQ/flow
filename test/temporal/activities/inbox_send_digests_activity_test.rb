# frozen_string_literal: true

require "test_helper"

class Activities::Inbox::SendDigestsActivityTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  setup do
    @company = create(:company, name: "Contoso")
    @user = create(:user, company: @company, inbox_digest: true)
  end

  test "mails what arrived unread since the last digest, once, to people who asked for it" do
    create(:notification, user: @user, company: @company)
    create(:notification, :read, user: @user, company: @company)
    create(:notification, user: @user, company: @company, last_occurred_at: 2.days.ago)
    quiet = create(:user, company: @company)
    create(:notification, user: quiet, company: @company)

    result = nil
    mails = capture_emails { result = run_activity(Activities::Inbox::SendDigestsActivity) }

    assert_equal 1, result.symbolize_keys[:sent_count].to_i
    mail = mails.sole
    assert_equal [ @user.email ], mail.to
    assert_includes mail.html_part.decoded, "Contoso"

    assert_no_emails { run_activity(Activities::Inbox::SendDigestsActivity) }
  end
end
