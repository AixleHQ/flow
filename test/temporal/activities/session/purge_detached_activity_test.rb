# frozen_string_literal: true

require "test_helper"

class Activities::Session::PurgeDetachedActivityTest < ActiveSupport::TestCase
  test "purges the sessions of deleted projects and reports the counts" do
    company = create(:company)
    user = create(:user, :admin, company: company)
    session = create(:terminal_session, :agent_session, :collected, user: user, company: company)
    session.update_columns(purge_requested_at: 1.hour.ago)

    result = run_activity(Activities::Session::PurgeDetachedActivity)

    assert_equal({ purged: 1, pending: 0 }, result.symbolize_keys)
    assert_not TerminalSession.exists?(session.id)
  end
end
