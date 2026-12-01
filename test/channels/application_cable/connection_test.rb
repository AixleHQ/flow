# frozen_string_literal: true

require "test_helper"

module ApplicationCable
  class ConnectionTest < ActionCable::Connection::TestCase
    include ActionCable::TestHelper

    setup do
      @user = create(:user, :with_company)
    end

    test "connects with valid session and assigns current_user" do
      connect "/cable", session: { user_id: @user.id }

      assert_equal @user, connection.current_user
    end

    test "signing a user out everywhere drops their open connection" do
      user_session = create(:user_session, user: @user)
      connect "/cable", session: { user_session_id: user_session.id }

      assert_broadcast_on("action_cable/#{connection.connection_identifier}", type: "disconnect", reconnect: true) do
        UserSession.revoke_all_for!(@user)
      end
    end

    # Such a cookie has no session row, so revoking the rows would leave it working.
    test "a cookie from before database sessions is refused once its user has signed out everywhere" do
      UserSession.revoke_all_for!(@user)

      assert_reject_connection { connect "/cable", session: { user_id: @user.id } }
    end

    test "a connection without a signed-in user is refused" do
      assert_reject_connection { connect "/cable" }
    end
  end
end
