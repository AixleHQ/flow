# frozen_string_literal: true

require "test_helper"

class Web::Company::TemplatesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @company = create(:company)
    @publisher = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @colleague = create(:user, :employee, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @template = create_catalog_template.tap do |row|
      row.update!(company: @company, namespace: CatalogTemplate.company_namespace(@company), published_by: @publisher)
    end
    create_catalog_template("dev-team-sdlc", commit_sha: "b" * 40).tap { |row| row.update!(slug: "public-one") }
  end

  test "lists the company's own templates, not the public ones" do
    sign_in_as(@colleague)

    get company_templates_path

    assert_response :success
    assert_inertia_page "Templates/CompanyIndexPage"
    assert_inertia_props { |props| props[:templates].pluck(:identifier) == [ @template.identifier ] }
  end

  test "the Workflow Catalog's address leads to the company's templates" do
    sign_in_as(@colleague)

    get "/company/#{@company.slug}/workflow_catalog"

    assert_redirected_to "/company/#{@company.slug}/templates"
  end

  test "only its publisher, the owner of its project or an admin withdraws a template" do
    sign_in_as(@colleague)
    delete company_template_path(@template)
    assert_not @template.reload.revoked?

    reset!
    sign_in_as(@publisher)
    delete company_template_path(@template)

    assert_redirected_to company_templates_path
    assert @template.reload.revoked?
    assert_match(/Withdrawn by/, @template.revocation_reason)
  end
end
