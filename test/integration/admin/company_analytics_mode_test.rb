# frozen_string_literal: true

require "test_helper"

# The Privacy Policy promises a customer can have session recordings turned off
# by asking us. A super admin does it here, and leaves a trail of who did.
class Admin::CompanyAnalyticsModeTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
  end

  def update!(mode)
    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, analytics_mode: mode }
    }
  end

  test "a new company has analytics on" do
    assert_equal "on", @company.analytics_mode
  end

  test "a super admin sets the mode, and the change is audited with who made it" do
    admin = create(:user, :super_admin, :onboarding_completed, company: create(:company),
                                                               password: AuthHelper::TEST_PASSWORD)
    sign_in_as(admin)

    update!("recordings_off")

    assert_response :redirect
    assert_equal "recordings_off", @company.reload.analytics_mode
    audit = Audit.find_by!(auditable: @company, action: "analytics_mode_change")
    assert_equal admin, audit.user
    assert_equal({ "analytics_mode" => %w[on recordings_off] }, audit.audited_changes)
  end

  test "saving the company without changing the mode audits nothing" do
    sign_in_as(create(:user, :super_admin, :onboarding_completed, company: create(:company),
                                                                  password: AuthHelper::TEST_PASSWORD))

    update!("on")

    assert_not Audit.exists?(auditable: @company, action: "analytics_mode_change")
  end

  test "a mode nobody recognises is refused" do
    sign_in_as(create(:user, :super_admin, :onboarding_completed, company: create(:company),
                                                                  password: AuthHelper::TEST_PASSWORD))

    update!("sometimes")

    assert_response :unprocessable_entity
    assert_equal "on", @company.reload.analytics_mode
  end

  test "a company admin cannot change it" do
    company_admin = create(:user, :onboarding_completed, company: @company, membership_role: "admin",
                                                         password: AuthHelper::TEST_PASSWORD)
    sign_in_as(company_admin)

    update!("off")

    assert_redirected_to admin_login_path
    assert_equal "on", @company.reload.analytics_mode
  end
end
