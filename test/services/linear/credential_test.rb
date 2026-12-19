# frozen_string_literal: true

require "test_helper"

class Linear::CredentialTest < ActiveSupport::TestCase
  TOKEN = "https://api.linear.app/oauth/token"

  setup { with_linear_oauth_app }

  # Holds a grant Linear has since replaced.
  def refused_connection(**attributes)
    connection = create(:integration, :linear_oauth, **attributes)
    connection.update!(credentials_data: connection.credentials_data.merge("expires_at" => 1.day.ago.iso8601))
    connection.update_columns(status: "error", settings: connection.settings.merge("error" => Linear::Credential::REAUTHORIZE))
    connection
  end

  test "an API key is the header as it is and cannot be renewed" do
    integration = create(:integration, :linear, :active)
    credential = Linear::Credential.new(integration)

    assert_equal({ "Authorization" => integration.credentials_data["api_key"] }, credential.authorization_headers)
    assert_equal "not_authorized", assert_raises(Trackers::Error) { credential.invalidate! }.code
  end

  test "an expired OAuth token is refreshed once and the rotated refresh token is stored" do
    integration = create(:integration, :linear_oauth, :active)
    integration.credentials_data = integration.credentials_data.merge("expires_at" => 1.minute.from_now.iso8601)
    integration.save!
    refresh = stub_request(:post, TOKEN).with(body: hash_including("grant_type" => "refresh_token", "refresh_token" => "lin_refresh"))
                                        .to_return(status: 200, body: { access_token: "new-token", refresh_token: "rotated", expires_in: 86_399 }.to_json)

    assert_equal({ "Authorization" => "Bearer new-token" }, Linear::Credential.new(integration).authorization_headers)
    assert_equal({ "Authorization" => "Bearer new-token" }, Linear::Credential.new(integration.reload).authorization_headers)
    assert_requested refresh, times: 1
    assert_equal "rotated", integration.reload.credentials_data["refresh_token"]
  end

  test "a refused refresh puts every connection holding the grant in error and asks for a reconnect" do
    integration = create(:integration, :linear_oauth, :active)
    sibling = create(:integration, :linear_oauth, :active)
    stub_request(:post, TOKEN).to_return(status: 400, body: { error: "invalid_grant" }.to_json)

    credential = Linear::Credential.new(integration)
    credential.authorization_headers

    assert_equal "not_authorized", assert_raises(Trackers::Error) { credential.invalidate! }.code
    [ integration, sibling ].each do |connection|
      assert_equal [ "error", Linear::Credential::REAUTHORIZE ], [ connection.reload.status.to_s, connection.settings["error"] ]
    end
  end

  test "a refresh reaches every app connection to the workspace, in any company, and brings back the ones in error" do
    integration = create(:integration, :linear_oauth, :active)
    integration.update!(credentials_data: integration.credentials_data.merge("expires_at" => 1.minute.from_now.iso8601))
    refused = refused_connection
    pending = refused_connection(linear_teams: [])
    api_key = create(:integration, :linear, :active)
    elsewhere = create(:integration, :linear_oauth, :active)
    elsewhere.update_columns(settings: elsewhere.settings.merge("organization_id" => "another-workspace"))
    as_a_person = create(:integration, :linear_oauth, :active)
    as_a_person.update!(credentials_data: as_a_person.credentials_data.merge("expires_at" => 1.day.ago.iso8601))
    as_a_person.update_columns(settings: as_a_person.settings.merge("tracker_identity" => { "id" => "a-member" }))
    stub_request(:post, TOKEN).with(body: hash_including("refresh_token" => "lin_refresh"))
                              .to_return(status: 200, body: { access_token: "new-token", refresh_token: "rotated", expires_in: 86_399 }.to_json)

    assert_equal({ "Authorization" => "Bearer new-token" }, Linear::Credential.new(integration).authorization_headers)

    [ integration, refused, pending ].each do |connection|
      assert_equal [ "new-token", "rotated" ], connection.reload.credentials_data.values_at("access_token", "refresh_token")
      assert_nil connection.settings["error"]
    end
    assert_equal [ "active", "inactive" ], [ refused.status.to_s, pending.status.to_s ]
    assert_equal api_key.credentials_data, api_key.reload.credentials_data
    assert_equal "lin_oauth_token", elsewhere.reload.credentials_data["access_token"]
    assert_equal "lin_oauth_token", as_a_person.reload.credentials_data["access_token"], "a grant acting as a person is not the app's"
  end

  test "a connection whose grant another connection replaced takes the newer grant instead of refreshing" do
    integration = create(:integration, :linear_oauth, :active)
    newer = create(:integration, :linear_oauth, :active)
    newer.update!(credentials_data: { "access_token" => "newer-token", "refresh_token" => "newer-refresh",
                                      "expires_at" => 23.hours.from_now.iso8601 })
    refresh = stub_request(:post, TOKEN)

    credential = Linear::Credential.new(integration)
    credential.authorization_headers

    assert_equal({ "Authorization" => "Bearer newer-token" }, credential.tap(&:invalidate!).authorization_headers)
    assert_not_requested refresh
    assert_equal "newer-refresh", integration.reload.credentials_data["refresh_token"]
  end
end
