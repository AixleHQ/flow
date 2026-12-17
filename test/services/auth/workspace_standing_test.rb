# frozen_string_literal: true

require "test_helper"

class Auth::WorkspaceStandingTest < ActiveSupport::TestCase
  setup { open_signup(true) }

  def open_signup(open)
    Settings.stubs(:deployment).returns(Hashie::Mash.new(mode: Deployment::SAAS))
    Settings.stubs(:registration).returns(Hashie::Mash.new(enabled: open))
  end

  def user = @user ||= create(:user, email: "dana@fabrikam.example")

  def standing = Auth::WorkspaceStanding.new(user).to_h

  test "an invitation not yet accepted is named with the day its link stops working" do
    travel_to Time.zone.parse("2026-03-02 16:35") do
      create(:company_membership, :invited, user: user, invited_by: create(:user),
                                            company: create(:company, name: "Northwind Traders"))
    end

    travel_to Time.zone.parse("2026-03-04 10:00") do
      assert_equal [ { workspace: "Northwind Traders", invited_on: "2026-03-02", expires_on: "2026-03-09", expired: false } ],
                   standing[:invitations]
    end
  end

  test "an invitation past its week is told as expired" do
    travel_to(Time.zone.parse("2026-03-02 16:35")) { create(:company_membership, :invited, user: user) }

    travel_to Time.zone.parse("2026-03-20 10:00") do
      assert_equal true, standing[:invitations].sole[:expired] # rubocop:disable Minitest/AssertTruthy
    end
  end

  # Domain auto-join into a workspace that approves newcomers writes an invited
  # row nobody sent: that one waits on an administrator.
  test "a request to join waits on approval and is not an invitation" do
    create(:company_membership, user: user, company: create(:company, name: "Gated Corp"), state: "invited")

    assert_equal [ "Gated Corp" ], standing[:requests]
    assert_empty standing[:invitations]
  end

  test "suspended and removed access are told apart" do
    create(:company_membership, :suspended, user: user, company: create(:company, name: "Paused Inc"))
    create(:company_membership, :revoked, user: user, company: create(:company, name: "Former Ltd"))

    assert_equal [ "Paused Inc" ], standing[:suspended]
    assert_equal [ "Former Ltd" ], standing[:removed]
  end

  test "a workspace pending deletion is named, with the address to write to" do
    company = create(:company, name: "Closing Co")
    create(:company_membership, user: user, company: company)
    company.schedule_deletion
    company.save!

    assert_equal [ "Closing Co" ], standing[:pending_deletion]
    assert_equal Settings.support_email, standing[:support_email]
  end

  test "a workspace that is not running is no way in, so it is not named" do
    create(:company_membership, :invited, user: user, company: create(:company, state: "archived"))

    assert_empty standing[:invitations]
  end

  test "the address's domain is offered for a workspace of their own while nobody has it" do
    assert_equal "fabrikam.example", standing[:domain]
    assert_equal true, standing[:can_create_workspace] # rubocop:disable Minitest/AssertTruthy
  end

  test "a domain a workspace already has is not offered" do
    create(:company, email_domain: "fabrikam.example")

    assert_equal false, standing[:can_create_workspace] # rubocop:disable Minitest/RefuteFalse
  end

  test "nothing is offered where strangers cannot sign up" do
    open_signup(false)

    assert_equal false, standing[:can_create_workspace] # rubocop:disable Minitest/RefuteFalse
  end
end
