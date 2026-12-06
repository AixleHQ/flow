# frozen_string_literal: true

require "test_helper"

# `aixle-google-token --role <name>` posts here with the role in a header; the body is the
# token document, and on failure what the role's owner must change.
class GoogleAccess::RoleTokenTest < ActionDispatch::IntegrationTest
  PATH = "/cloud/aws/credentials"

  setup do
    @world = google_step_session
    @sts = stub_google_sts_client!
    stub_container_runtime
  end

  test "an attached role comes back as a bare token document" do
    post PATH, headers: headers(role: "reports")

    assert_response :ok
    assert_equal "application/json", response.media_type
    doc = JSON.parse(response.body)
    assert doc["access_token"].start_with?("ya29.fake-")
    assert_equal "Bearer", doc["token_type"]
  end

  test "a role the step does not have is forbidden, and says so" do
    post PATH, headers: headers(role: "someone-elses")

    assert_response :forbidden
    body = JSON.parse(response.body)
    assert_equal "not_entitled", body["error"]
    assert_match(/"someone-elses" is not attached to this step/, body["message"])
  end

  test "a refused binding is a bad gateway naming the kind of failure and the member to grant" do
    @sts.raise_on = { service_account_token: GoogleAccess::TrustError.new("denied") }

    post PATH, headers: headers(role: "reports")

    assert_response :bad_gateway
    body = JSON.parse(response.body)
    assert_equal "google_trust", body["error"]
    assert_includes body["message"], @world[:role].principal_set("kind", "workflow")
  end

  test "the session key is still required" do
    post PATH, headers: headers(role: "reports").merge("X-Cloud-Key" => "wrong")

    assert_response :unauthorized
    assert_empty @sts.calls
  end

  private

  def headers(role:)
    session = @world[:session]
    { "X-Session-Id" => session.id.to_s, "X-Cloud-Key" => CloudAuth::SessionKey.generate(session),
      CloudCredentialsController::GOOGLE_ROLE_HEADER => role }
  end
end
