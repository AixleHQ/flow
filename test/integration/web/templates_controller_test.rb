# frozen_string_literal: true

require "test_helper"

class Web::TemplatesControllerTest < ActionDispatch::IntegrationTest
  setup do
    @template = create_catalog_template
  end

  test "a guest can browse the catalog" do
    get templates_path

    assert_response :success
    assert_inertia_page "Templates/IndexPage"
    assert_inertia_props do |props|
      props[:templates].pluck(:identifier) == [ "acme/dev-team-sdlc" ] && props[:signedIn] == false && props[:currentUser].nil?
    end
  end

  test "a revoked template is not listed" do
    @template.update!(revoked_at: Time.current, revocation_reason: "Broken.")

    get templates_path

    assert_inertia_props { |props| props[:templates].empty? }
  end

  test "a guest can read a template and is pointed at the install page for its version" do
    get template_path("acme", "dev-team-sdlc")

    assert_response :success
    assert_inertia_page "Templates/ShowPage"
    assert_inertia_props do |props|
      props[:installPath] == install_template_path("acme", "dev-team-sdlc", version: 3) &&
        props[:template][:boardColumns] == [ "Backlog", "Tech Design", "Code Review", "Done" ]
    end
  end

  test "a company's template is the company's: its people read it with their actions, outsiders get a 404" do
    company = create(:company)
    publisher = create(:user, :employee, :onboarding_completed, company: company, password: AuthHelper::TEST_PASSWORD)
    source = create(:project, company: company, owner: publisher)
    @template.update!(company: company, namespace: CatalogTemplate.company_namespace(company), published_by: publisher,
                      source_project: source)

    get template_path(@template.namespace, @template.slug)
    assert_response :not_found

    sign_in_as(publisher)
    get template_path(@template.namespace, @template.slug)

    assert_inertia_props do |props|
      actions = props[:companyActions]
      props[:template][:source] == "company" &&
        actions[:withdrawPath] == company_template_path(@template, company_slug: company.slug) &&
        actions[:newVersionPath] == company_project_aixle_builder_start_path(source, company_slug: company.slug) &&
        actions[:newVersionBlocked].nil?
    end
  end

  test "Install on a company's template goes to that company, whichever one the person was last on" do
    company = create(:company)
    member = create(:user, :employee, :onboarding_completed, company: company, password: AuthHelper::TEST_PASSWORD)
    @template.update!(company: company, namespace: CatalogTemplate.company_namespace(company))
    sign_in_as(member)

    get install_template_path(@template.namespace, @template.slug, version: 3)

    assert_redirected_to new_company_template_install_path(namespace: @template.namespace, slug: @template.slug,
                                                           version: 3, company_slug: company.slug)
  end

  test "the catalog tells the sidebar what the signed-in person may do in their company" do
    company = create(:company)
    admin, viewer = %i[admin viewer].map do |role|
      create(:user, role, :onboarding_completed, company: company, password: AuthHelper::TEST_PASSWORD)
    end

    { admin => [ true, true ], viewer => [ false, false ] }.each do |user, expected|
      sign_in_as(user)
      get templates_path

      assert_inertia_props { |props| assert_equal expected, props[:permissions].values_at(:isAdmin, :canWrite) }
    end
  end

  test "an unknown template is a 404" do
    get template_path("acme", "no-such-template")

    assert_response :not_found
  end
end
