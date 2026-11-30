# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261130133011_end_operator_sessions_started_without_codes")

class EndOperatorSessionsStartedWithoutCodesTest < ActiveSupport::TestCase
  def migrate
    migration = EndOperatorSessionsStartedWithoutCodes.new
    migration.suppress_messages { migration.up }
  end

  test "ends every operator session and impersonation, and nobody else's" do
    operator = create(:user, :super_admin)
    member = create(:user, :employee)
    operators_own = UserSession.start!(user: operator)
    impersonation = UserSession.start!(user: member, impersonator: operator)
    members_own = UserSession.start!(user: member)

    migrate

    refute_predicate operators_own.reload, :live?
    refute_predicate impersonation.reload, :live?
    assert_predicate members_own.reload, :live?
  end
end
