# frozen_string_literal: true

require "test_helper"

# The company-facing surface for AD-4/AD-7: an owner decides which sign-in
# methods this company accepts, and the guard refuses an edit that would strand
# somebody rather than writing it and apologising later.
class Web::Company::AuthPoliciesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @password = IdentityProvider.password
    @google = IdentityProvider.deployment!("google")

    @owner = create(:user, :onboarding_completed, company: @company, membership_role: "owner",
                           password: AuthHelper::TEST_PASSWORD, password_confirmation: AuthHelper::TEST_PASSWORD)
    @admin = create(:user, :onboarding_completed, company: @company, membership_role: "admin",
                           password: AuthHelper::TEST_PASSWORD, password_confirmation: AuthHelper::TEST_PASSWORD)

    @member = create(:user, :onboarding_completed, company: @company,
                            password: AuthHelper::TEST_PASSWORD, password_confirmation: AuthHelper::TEST_PASSWORD)
  end

  test "an admin can see which methods the company accepts" do
    sign_in_as(@admin)

    get company_settings_access_path

    assert_response :success
    assert_match "Google", response.body
  end

  test "an ordinary member cannot even look" do
    # The list of accepted methods is a map of the workspace's doors: it tells
    # whoever can read it which one to go at. Members have no use for it.
    sign_in_as(@member)

    get company_settings_access_path

    assert_redirected_to root_path
  end

  test "an owner can turn a method off" do
    sign_in_as(@owner)

    put company_auth_policy_path(@google), params: { enabled: false }

    assert_redirected_to company_settings_access_path
    refute CompanyAuthPolicy.find_by(company: @company, identity_provider: @google).enabled
  end

  test "a non-admin member cannot change anything" do
    sign_in_as(@member)

    put company_auth_policy_path(@google), params: { enabled: false }

    assert CompanyAuthPolicy.find_by(company: @company, identity_provider: @google).enabled
  end

  # An admin who could switch methods off could shut the owners out.
  test "an admin who is not an owner sees the methods but cannot change them" do
    sign_in_as(@admin)

    put company_auth_policy_path(@google), params: { enabled: false }

    assert_equal "You are not authorized to perform this action.", flash[:alert]
    assert CompanyAuthPolicy.find_by(company: @company, identity_provider: @google).enabled
  end

  test "an edit that would strand members is refused and names them" do
    sign_in_as(@owner)

    put company_auth_policy_path(@password), params: { enabled: false }

    assert_redirected_to company_settings_access_path
    # Nothing written, and the refusal carries who would have been locked out.
    assert CompanyAuthPolicy.find_by(company: @company, identity_provider: @password).enabled
    follow_redirect!
    assert_match @owner.email, response.body
  end

  test "another company's connection is not reachable from here" do
    other = create(:company)
    foreign = create(:identity_provider, company: other, kind: "oidc")
    sign_in_as(@owner)

    put company_auth_policy_path(foreign), params: { enabled: true }

    # Scoped lookup, so a guessed id is a 404 rather than a cross-tenant write.
    assert_response :not_found
    refute CompanyAuthPolicy.exists?(company: @company, identity_provider: foreign)
  end
end
