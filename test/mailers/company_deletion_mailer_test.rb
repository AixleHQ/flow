# frozen_string_literal: true

require "test_helper"

class CompanyDeletionMailerTest < ActionMailer::TestCase
  test "it tells an owner when the company goes, that nobody can sign in, and whom to write to" do
    company = create(:company, name: "Acme Robotics")
    owner = create(:user, email: "owner@acme-robotics.example", company: company, membership_role: "owner")
    travel_to(Time.zone.parse("2026-12-17 10:00")) do
      company.schedule_deletion
      company.save!
    end

    email = CompanyDeletionMailer.scheduled(company, owner)

    assert_equal [ "owner@acme-robotics.example" ], email.to
    assert_equal "Acme Robotics will be deleted on June 17, 2027", email.subject
    [ email.text_part.decoded, email.html_part.decoded ].each do |body|
      assert_includes body, "pending deletion"
      assert_includes body, "June 17, 2027"
      assert_includes body, Settings.support_email
    end
  end
end
