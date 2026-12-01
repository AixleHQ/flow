# frozen_string_literal: true

require "test_helper"

class Auth::OperatorAccountsTest < ActiveSupport::TestCase
  test "adds an operator with a password and live codes, and records that the console did it" do
    added = Auth::OperatorAccounts.add!(email: "ops@operator.example", name: "Ops Person")

    user = added.user.reload
    assert user.super_admin?
    assert user.active?
    assert_equal "Ops Person", user.name
    assert user.authenticate(added.password)
    assert_includes added.totp_uri, "secret=#{user.totp_secret}"
    assert user.verify_totp(ROTP::TOTP.new(user.totp_secret).now)
    assert_equal %w[operator_added totp_provisioned], Audit.where(auditable: user).order(:version).pluck(:action)
    assert_equal [ "the console" ], Audit.where(auditable: user).distinct.pluck(:username)
  end

  test "names the operator after their address when no name is given" do
    assert_equal "ops", Auth::OperatorAccounts.add!(email: "ops@operator.example").user.name
  end

  test "never takes over an existing account" do
    member = create(:user, :employee, email: "taken@example.com")

    assert_raises(ActiveRecord::RecordInvalid) { Auth::OperatorAccounts.add!(email: "Taken@example.com") }

    refute_predicate member.reload, :super_admin?
    assert_empty Audit.where(action: "operator_added")
  end

  test "removing an operator takes the access away, suspends the account and ends its sessions" do
    operator = create(:user, :super_admin, email: "leaving@operator.example")
    user_session = UserSession.start!(user: operator)

    Auth::OperatorAccounts.remove!(email: "Leaving@operator.example")

    operator.reload
    refute_predicate operator, :super_admin?
    assert operator.suspended?
    assert user_session.reload.revoked_at
    assert_equal "operator_removed", Audit.where(auditable: operator).sole.action
  end

  test "removing refuses an address that is not an operator's" do
    member = create(:user, :employee)

    assert_raises(ActiveRecord::RecordNotFound) { Auth::OperatorAccounts.remove!(email: member.email) }

    assert member.reload.active?
  end
end
