# frozen_string_literal: true

require "test_helper"

# Product analytics is on for every company; a super admin turns it off for one
# here, and leaves a trail of who did.
class Admin::CompanyAnalyticsEnabledTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
  end

  def update!(enabled)
    patch admin_company_path(@company), params: {
      company: { name: @company.name, email_domain: @company.email_domain, analytics_enabled: enabled }
    }
  end

  def sign_in_super_admin
    create(:user, :super_admin, :onboarding_completed, company: create(:company),
                                                       password: AuthHelper::TEST_PASSWORD).tap { sign_in_as(it) }
  end

  test "a new company has analytics on" do
    assert_predicate @company, :analytics_enabled?
  end

  test "a super admin turns it off, and the change is audited with who made it" do
    admin = sign_in_super_admin

    update!("0")

    assert_response :redirect
    assert_not @company.reload.analytics_enabled?
    audit = Audit.find_by!(auditable: @company, action: "analytics_enabled_change")
    assert_equal admin, audit.user
    assert_equal({ "analytics_enabled" => [ true, false ] }, audit.audited_changes)
  end

  test "saving the company without changing it audits nothing" do
    sign_in_super_admin

    update!("1")

    assert_not Audit.exists?(auditable: @company, action: "analytics_enabled_change")
  end

  test "a company admin cannot change it" do
    company_admin = create(:user, :onboarding_completed, company: @company, membership_role: "admin",
                                                         password: AuthHelper::TEST_PASSWORD)
    sign_in_as(company_admin)

    update!("0")

    assert_redirected_to admin_login_path
    assert_predicate @company.reload, :analytics_enabled?
  end
end
