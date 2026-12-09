# frozen_string_literal: true

require "test_helper"

module Cursor
  # Contract test for the Cursor transport layer: the request it sends, the
  # WorkOS session cookie it builds, and how each failure mode maps onto the
  # error hierarchy.
  class ApiTest < ActiveSupport::TestCase
    test "usage_summary builds the WorkOS session cookie from the token's sub claim" do
      token = jwt_with_sub("auth0|user_123")
      cookie = "WorkosCursorSessionToken=auth0%7Cuser_123%3A%3A#{token}"

      request = stub_request(:get, Api::USAGE_SUMMARY_URL)
                .with(headers: {
                  "Cookie" => cookie,
                  "Origin" => Api::DASHBOARD_ORIGIN,
                  "Referer" => "#{Api::DASHBOARD_ORIGIN}/dashboard"
                })
                .to_return(status: 200, body: { individualUsage: {} }.to_json,
                           headers: { "Content-Type" => "application/json" })

      assert_equal({ "individualUsage" => {} }, Api.usage_summary(access_token: token))
      assert_requested request
    end

    test "usage_summary raises UnauthorizedError on 401 so the caller can signal re-auth" do
      stub_request(:get, Api::USAGE_SUMMARY_URL).to_return(status: 401, body: "expired")

      error = assert_raises(Api::UnauthorizedError) { Api.usage_summary(access_token: "stale") }

      assert_equal 401, error.status
      assert_equal "expired", error.body
      assert_match(/usage_summary failed: HTTP 401/, error.message)
    end

    test "usage_summary raises HTTPError on any other failure status" do
      stub_request(:get, Api::USAGE_SUMMARY_URL).to_return(status: 500, body: "boom")

      error = assert_raises(Api::HTTPError) { Api.usage_summary(access_token: "tok") }

      assert_equal 500, error.status
      refute_kind_of Api::UnauthorizedError, error
    end

    test "usage_summary raises ParseError on a body that is not a JSON object" do
      stub_request(:get, Api::USAGE_SUMMARY_URL).to_return(status: 200, body: "not json")
      assert_raises(Api::ParseError) { Api.usage_summary(access_token: "tok") }

      stub_request(:get, Api::USAGE_SUMMARY_URL).to_return(status: 200, body: "[]")
      assert_raises(Api::ParseError) { Api.usage_summary(access_token: "tok") }
    end

    test "me posts a Connect JSON call with the bearer token and returns the account" do
      request = stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetMe")
                .with(body: "{}", headers: { "Authorization" => "Bearer tok", "Content-Type" => "application/json",
                                             "Connect-Protocol-Version" => "1" })
                .to_return(status: 200, body: { userId: 4242, teamId: 77, isEnterpriseUser: true }.to_json)

      assert_equal({ "userId" => 4242, "teamId" => 77, "isEnterpriseUser" => true }, Api.me(access_token: "tok"))
      assert_requested request
    end

    test "usage_events sends the range as strings and names the team only when given" do
      page = { usageEventsDisplay: [ { timestamp: "1000", conversationId: "c-1" } ], totalUsageEventsCount: 1 }
      personal = stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetFilteredUsageEvents")
                 .with(body: { startDate: "1000", endDate: "2000", page: 1, pageSize: 50 }.to_json)
                 .to_return(status: 200, body: page.to_json)
      team = stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetFilteredUsageEvents")
             .with(body: { startDate: "1000", endDate: "2000", page: 2, pageSize: 50, teamId: 77 }.to_json)
             .to_return(status: 200, body: page.to_json)

      result = Api.usage_events(access_token: "tok", start_ms: 1000, end_ms: 2000, page: 1, page_size: 50)
      Api.usage_events(access_token: "tok", start_ms: 1000, end_ms: 2000, page: 2, page_size: 50, team_id: 77)

      assert_equal "c-1", result["usageEventsDisplay"].first["conversationId"]
      assert_requested personal
      assert_requested team
    end

    test "usage_events raises UnauthorizedError for a team the token does not belong to" do
      stub_request(:post, "#{Api::DASHBOARD_SERVICE_URL}/GetFilteredUsageEvents")
        .to_return(status: 401, body: { code: "unauthenticated", message: "User not authorized for this team" }.to_json)

      assert_raises(Api::UnauthorizedError) do
        Api.usage_events(access_token: "tok", start_ms: 1, end_ms: 2, page: 1, page_size: 50, team_id: 99)
      end
    end

    private

    # Minimal unsigned JWT carrying a `sub` claim (the signature segment is
    # irrelevant — the transport reads the payload without verifying).
    def jwt_with_sub(sub)
      header = Base64.urlsafe_encode64({ alg: "none" }.to_json, padding: false)
      payload = Base64.urlsafe_encode64({ sub: sub }.to_json, padding: false)
      "#{header}.#{payload}.sig"
    end
  end
end
