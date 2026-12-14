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

    test "an Aixle app connects with the access token it signed in with" do
      grant = create(:mcp_auth_grant, user: @user)

      connect "/cable", headers: { "Authorization" => "Bearer #{MCPAuthToken.issue!(grant, 'access')}" }

      assert_equal @user, connection.current_user
      assert_equal grant, connection.client_grant
    end

    test "a token that is not a live sign-in of an Aixle app is refused, even beside a signed-in cookie" do
      mcp_only = MCPAuthToken.issue!(create(:mcp_auth_grant, :mcp_only, user: @user), "access")
      revoked_grant = create(:mcp_auth_grant, user: @user)
      revoked = MCPAuthToken.issue!(revoked_grant, "access")
      revoked_grant.revoke!

      [ mcp_only, revoked, "aoat_unknown" ].each do |token|
        assert_reject_connection do
          connect "/cable", session: { user_id: @user.id }, headers: { "Authorization" => "Bearer #{token}" }
        end
      end
    end
  end
end
