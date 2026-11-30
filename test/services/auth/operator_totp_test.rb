# frozen_string_literal: true

require "test_helper"

class Auth::OperatorTotpTest < ActiveSupport::TestCase
  setup do
    @actor = create(:user, :super_admin)
    @operator = create(:user, super_admin: true)
  end

  test "sets up live codes for an operator and records who did it" do
    uri = Auth::OperatorTotp.provision!(@operator, actor: @actor, remote_address: "203.0.113.9", request_uuid: "req-1")

    @operator.reload
    assert @operator.totp_enabled?
    assert_includes uri, "secret=#{@operator.totp_secret}"
    assert @operator.verify_totp(ROTP::TOTP.new(@operator.totp_secret).now)

    audit = Audit.where(auditable: @operator).sole
    assert_equal "totp_provisioned", audit.action
    assert_equal @actor, audit.user
    assert_equal "#{@actor.email} set up authentication codes for #{@operator.email}", audit.comment
    assert_equal [ "203.0.113.9", "req-1" ], [ audit.remote_address, audit.request_uuid ]
  end

  test "replacing the codes stops the old ones working" do
    Auth::OperatorTotp.provision!(@operator, actor: @actor)
    old_secret = @operator.reload.totp_secret

    Auth::OperatorTotp.provision!(@operator, actor: @actor)

    refute_equal old_secret, @operator.reload.totp_secret
    refute @operator.verify_totp(ROTP::TOTP.new(old_secret).now, drift: 0)
  end

  test "the console sets them up with nobody to name" do
    Auth::OperatorTotp.provision!(@operator)

    audit = Audit.where(auditable: @operator).sole
    assert_nil audit.user
    assert_equal "the console set up authentication codes for #{@operator.email}", audit.comment
  end

  test "refuses anyone who is not an operator, and changes nothing" do
    member = create(:user, :employee)

    assert_raises(Auth::OperatorTotp::NotAnOperator) { Auth::OperatorTotp.provision!(member, actor: @actor) }

    refute_predicate member.reload, :totp_enabled?
    assert_empty Audit.where(auditable: member)
  end

  test "a session has proved the codes only once a totp proof is recorded on it" do
    user_session = UserSession.start!(user: @actor)
    Auth::SessionService.record_proof(user_session, IdentityProvider.password)

    refute Auth::OperatorTotp.proved?(user_session)

    Auth::SessionService.record_proof(user_session, IdentityProvider.deployment!("totp"))

    assert Auth::OperatorTotp.proved?(user_session)
    refute Auth::OperatorTotp.proved?(nil)
  end
end
