# frozen_string_literal: true

require "test_helper"

# Where the browser may report to PostHog and record a session. The server
# decides: the page only ever loads analytics when this prop is set, and only
# records when it says `record`.
class Web::AnalyticsTest < ActionDispatch::IntegrationTest
  include ActiveJob::TestHelper

  setup do
    @company = create(:company)
    @user = create(:user, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
  end

  def shared_props
    captured = nil
    assert_inertia_props do |props|
      captured = props
      true
    end
    captured
  end

  def analytics_prop = shared_props[:analytics]

  test "self-hosted, or hosted with no key, shares nothing to load" do
    sign_in_as(@user)
    get company_projects_path
    assert_nil analytics_prop

    enable_analytics!(api_key: nil)
    get company_projects_path
    assert_nil analytics_prop
  end

  test "the hosted product shares the key and the company context, not who the person is beyond an id" do
    enable_analytics!
    sign_in_as(@user)

    get company_projects_path

    prop = analytics_prop
    assert_equal "phc_test", prop[:key]
    assert_equal true, prop[:capture] # rubocop:disable Minitest/AssertTruthy
    assert_equal @user.id.to_s, prop[:distinctId]
    assert_equal @company.id, prop[:context][:companyId]
    assert_not_includes prop.to_json, @user.email
  end

  test "a session is recorded only once the person has accepted the current Terms of Use" do
    enable_analytics!
    sign_in_as(@user)

    get company_projects_path
    assert_equal false, analytics_prop[:record] # rubocop:disable Minitest/RefuteFalse

    create(:legal_acceptance, user: @user)
    get company_projects_path
    assert_equal true, analytics_prop[:record] # rubocop:disable Minitest/AssertTruthy
  end

  test "recordings off keeps events and drops every recording, Sentry Replay included" do
    enable_analytics!
    create(:legal_acceptance, user: @user)
    sign_in_as(@user)
    get company_projects_path
    assert_equal true, shared_props[:settings][:sentryReplay] # rubocop:disable Minitest/AssertTruthy

    @company.update!(analytics_mode: "recordings_off")
    get company_projects_path

    props = shared_props
    assert_equal "phc_test", props[:analytics][:key]
    assert_equal false, props[:analytics][:record] # rubocop:disable Minitest/RefuteFalse
    assert_equal false, props[:settings][:sentryReplay] # rubocop:disable Minitest/RefuteFalse
  end

  test "analytics off shares nothing to load and no Sentry Replay" do
    enable_analytics!
    @company.update!(analytics_mode: "off")
    sign_in_as(@user)

    get company_projects_path

    props = shared_props
    assert_nil props[:analytics]
    assert_equal false, props[:settings][:sentryReplay] # rubocop:disable Minitest/RefuteFalse
  end

  test "nothing is shared while a super admin impersonates" do
    enable_analytics!
    operator = create(:user, :super_admin, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(operator)
    post impersonate_admin_user_path(@user)

    get company_projects_path

    assert_nil analytics_prop
  end

  test "pages whose URL is a credential never capture" do
    enable_analytics!
    get magic_link_path(token: "not-a-real-token")
    assert_equal false, analytics_prop[:capture] # rubocop:disable Minitest/RefuteFalse

    get edit_password_reset_path(token: "not-a-real-token")
    assert_equal false, analytics_prop[:capture] # rubocop:disable Minitest/RefuteFalse
  end
end
