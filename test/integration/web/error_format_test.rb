# frozen_string_literal: true

require "test_helper"

# The JSON refusals outside /api/v1 have the same `code` and `message` as those inside it.
class Web::ErrorFormatTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @user = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @user)
  end

  test "a passkey sign-in with no challenge" do
    post passkey_login_path, params: { credential: { id: "x" } }, as: :json

    assert_refusal :unprocessable_entity, "no_challenge"
  end

  test "a passkey registration with no challenge" do
    sign_in_as(@user)

    post passkeys_path, params: { credential: { id: "x" } }, as: :json

    assert_refusal :unprocessable_entity, "no_challenge"
  end

  test "enrolling one-time codes twice" do
    sign_in_as(@user)
    post totp_path
    post confirm_totp_path, params: { code: ROTP::TOTP.new(response.parsed_body["secret"]).now }

    post totp_path

    assert_refusal :conflict, "already_enabled"
  end

  test "a consent change that names no switch" do
    sign_in_as(@user)

    patch profile_connection_act_as_consent_path("github", @project.id), params: {}, as: :json

    assert_refusal :unprocessable_entity, "invalid_parameter"
  end

  test "a YouTrack connection without a usable URL" do
    sign_in_as(@user)

    post youtrack_connect_company_project_integrations_path(@project), params: { instance_url: "nope" }, as: :json

    assert_refusal :unprocessable_content, "validation_failed"
  end

  test "a container's credential request without a valid session" do
    %w[/agents/credentials /agents/git/credentials /azure/git/credentials /cloud/aws/credentials].each do |path|
      post path, as: :json

      assert_refusal :unauthorized, "unauthenticated"
    end
  end

  private

  def assert_refusal(status, code)
    assert_response status
    body = response.parsed_body
    assert_equal code, body["code"]
    assert_predicate body["message"], :present?
    assert_empty body.keys - %w[code message details]
  end
end
