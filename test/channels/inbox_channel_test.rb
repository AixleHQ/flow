# frozen_string_literal: true

require "test_helper"

class InboxChannelTest < ActionCable::Channel::TestCase
  setup do
    @user = create(:user, :with_company)
    @grant = create(:mcp_auth_grant, user: @user)
  end

  test "streams the signal the person's Inbox page gets" do
    stub_connection current_user: @user, client_grant: @grant

    subscribe

    assert subscription.confirmed?
    assert_has_stream InertiaCable::Streams::StreamName.stream_name_from(Notifications.stream_for(@user))
  end

  test "a browser subscribes on its signed-in cookie alone" do
    stub_connection current_user: @user, client_grant: nil

    subscribe

    assert subscription.confirmed?
  end

  test "an app signed out since its socket opened stops hearing, and is told" do
    stub_connection current_user: @user, client_grant: @grant
    subscribe

    @grant.revoke!
    subscription.send(:end_when_signed_out)

    assert_no_streams
    assert_equal [ { "type" => "signed_out" } ], transmissions
  end

  test "an app whose sign-in already ended cannot subscribe" do
    @grant.revoke!
    stub_connection current_user: @user, client_grant: @grant

    subscribe

    assert subscription.rejected?
  end
end
