# frozen_string_literal: true

require "test_helper"

class CompanyPendingDeletionTest < ActiveSupport::TestCase
  include ActionMailer::TestHelper

  def mark(company)
    company.schedule_deletion
    company.save
  end

  test "a company is a customer unless an operator says otherwise, and only the known segments are taken" do
    company = create(:company)

    assert_equal "customer", company.account_segment
    company.account_segment = "reseller"
    assert_not company.valid?
    assert_includes company.errors[:account_segment], "is not included in the list"
  end

  test "marking a company gives it six months, and emails each of its owners once" do
    company = create(:company)
    owner = create(:user, company: company, membership_role: "owner")
    create(:user, company: company, membership_role: "admin")

    travel_to Time.zone.parse("2026-12-17 10:00") do
      assert_enqueued_emails 1 do
        assert mark(company), company.errors.full_messages.to_sentence
      end
      assert_enqueued_email_with CompanyDeletionMailer, :scheduled, args: [ company, owner ]
    end

    assert_equal "pending_deletion", company.reload.state
    assert_equal Time.zone.parse("2027-06-17 10:00"), company.deletion_due_at
  end

  test "restoring a company clears its deletion date and remembers when it came back" do
    company = create(:company)
    mark(company)

    travel_to Time.zone.parse("2027-01-05 09:00") do
      company.activate!
    end

    company.reload
    assert_equal "active", company.state
    assert_nil company.deletion_due_at
    assert_equal Time.zone.parse("2027-01-05 09:00"), company.deletion_restored_at
  end

  test "a company that ever paid is refused, and stays as it was" do
    company = create(:company, :billing_blocked, billing_block_reason: "canceled", first_paid_at: 1.year.ago)

    assert_not mark(company)
    assert_includes company.errors[:base].join, "never deleted"
    assert_equal "active", company.reload.state
  end

  test "a company a subscription still bills is refused until it is cancelled, whatever its first payment says" do
    stripe = create(:company, :subscribed)
    stripe.update_column(:first_paid_at, nil)
    aws = create(:company)
    create(:marketplace_license, :active, company: aws)

    [ stripe, aws ].each do |company|
      assert_not mark(company)
      assert_includes company.errors[:base].join, "cancel it before"
    end
  end

  test "the first subscription is stamped once, and a trial or a managed company is not a payment" do
    trial = create(:company, :trialing)
    managed = create(:company, :managed_by_aixle)
    company = create(:company, :billing_blocked, billing_block_reason: "awaiting_subscription",
                                                 billing_provider: Company::BILLING_PROVIDER_AWS_MARKETPLACE)

    assert_nil trial.first_paid_at
    assert_nil managed.first_paid_at
    assert_nil company.first_paid_at

    travel_to Time.zone.parse("2026-12-01 12:00") do
      company.update!(billing_state: "active", billing_block_reason: nil)
    end
    travel_to(Time.zone.parse("2026-12-10 12:00")) { company.update!(billing_state: "blocked", billing_block_reason: "canceled") }
    travel_to(Time.zone.parse("2026-12-20 12:00")) { company.update!(billing_state: "active", billing_block_reason: nil) }

    assert_equal Time.zone.parse("2026-12-01 12:00"), company.reload.first_paid_at
    assert_not_nil create(:company, :subscribed).first_paid_at
  end

  test "a member of a company pending deletion has no way in until it is restored" do
    company = create(:company)
    other = create(:company)
    user = create(:user, company: company, membership_role: "owner")
    create(:company_membership, user: user, company: other, role: "employee")

    mark(company)

    assert_equal [ other.id ], user.reload.active_memberships.map(&:company_id)
    assert_equal [ company.id ], user.company_memberships.of_companies_pending_deletion.pluck(:company_id)

    company.activate!

    assert_equal [ company.id, other.id ].sort, user.reload.active_memberships.map(&:company_id).sort
  end
end
