# frozen_string_literal: true

require "test_helper"

# The `features` shared prop is the only way a page learns about flags, so it
# must carry the client flags as the backend resolves them and nothing else.
# FeaturesResource takes its attributes from the shipped registry, so this runs
# against config/feature_flags.yml: external_runners (client) and coder_reap (not).
# Values are compared as a sliced hash, so a key that drops out of the payload fails.
class Web::FeaturesSharedPropTest < ActionDispatch::IntegrationTest
  def features_prop(path)
    get path
    captured = {}
    assert_inertia_props do |shared|
      captured[:features] = shared[:features]
      true
    end
    captured[:features]
  end

  def signed_in_company
    user = create(:user, :with_company, :onboarding_completed, password: AuthHelper::TEST_PASSWORD)
    sign_in_as(user)
    user.companies.first
  end

  # An Inertia visit to +path+; with +only+, a partial reload asking for those
  # props alone, as a cable-triggered `router.reload({ only: [...] })` does.
  def inertia_props(path, only: nil, component: nil)
    headers = { "X-Inertia" => "true" }
    headers.merge!("X-Inertia-Partial-Component" => component, "X-Inertia-Partial-Data" => only) if only
    get path, headers: headers

    assert_response :success
    response.parsed_body
  end

  test "a client: false flag never reaches the page" do
    signed_in_company

    features = features_prop(company_projects_path)

    client_keys = FeatureFlags.registry.definitions.select(&:client?).map { |d| d.key.to_s.camelize(:lower) }
    assert_equal client_keys.sort, features.to_h.keys.sort
    assert_equal({ "externalRunners" => false }, features.slice("externalRunners"))
    assert_not features.key?("coderReap")
    assert_not features.key?("coder_reap")
  end

  test "a company override is what that company's users see" do
    company = signed_in_company

    with_feature(:external_runners, true, company: company) do
      assert_equal({ "externalRunners" => true }, features_prop(company_projects_path).slice("externalRunners"))
    end
  end

  test "another company's override does not leak" do
    signed_in_company
    other = create(:company)

    with_feature(:external_runners, true, company: other) do
      assert_equal({ "externalRunners" => false }, features_prop(company_projects_path).slice("externalRunners"))
    end
  end

  test "an anonymous page gets the client flags at their global value" do
    with_feature(:external_runners, true) do
      features = features_prop(login_path)

      assert_equal({ "externalRunners" => true }, features.slice("externalRunners"))
    end
  end

  test "a partial reload that does not ask for features still re-evaluates them" do
    company = signed_in_company

    page = inertia_props(company_projects_path)
    assert_equal({ "externalRunners" => false }, page.dig("props", "features").slice("externalRunners"))

    with_feature(:external_runners, true, company: company) do
      props = inertia_props(company_projects_path, only: "flash", component: page.fetch("component")).fetch("props")

      assert_not props.key?("settings"), "the reload should have been partial"
      assert_equal({ "externalRunners" => true }, props["features"].slice("externalRunners"))
    end
  end

  # FeaturesResource declares its attributes from the shipped registry, which has
  # no project-scoped client flag. This adds the stubbed registry's one, and
  # removes it when the block ends.
  def with_project_client_flag
    # Load the class first: autoloaded inside the stub, it would keep the stub's attributes.
    attributes = FeaturesResource.instance_variable_get(:@_attributes)
    with_project_flag_registry(client: true) do |definition|
      attributes[definition.key] = proc { |company| FeatureFlags.client_value(definition, company: company, project: params[:project]) }
      yield
    ensure
      attributes.delete(definition.key)
    end
  end

  test "on a project page the features prop reflects the project override" do
    company = signed_in_company
    user = company.users.first
    project = create(:project, company: company, owner: user)
    sibling = create(:project, company: company, owner: user)

    with_project_client_flag do
      with_feature(:board_ai_summary, false, company: company) do
        with_feature(:board_ai_summary, true, project: project) do
          assert_equal({ "boardAiSummary" => true }, features_prop(company_project_aixle_builder_path(project)).slice("boardAiSummary"))
          assert_equal({ "boardAiSummary" => false }, features_prop(company_project_aixle_builder_path(sibling)).slice("boardAiSummary"))
          assert_equal({ "boardAiSummary" => false }, features_prop(company_projects_path).slice("boardAiSummary"))
        end
      end
    end
  end

  test "a project the user cannot open is read without the project" do
    company = signed_in_company
    user = company.users.first
    foreign = create(:project, :standalone)
    own = create(:project, company: company, owner: user)

    with_project_client_flag do
      with_feature(:board_ai_summary, true, project: foreign) do
        get company_project_aixle_builder_path(foreign)
        assert_response :not_found

        controller = Web::Company::Projects::AixleBuilderController.new
        controller.stubs(:current_user).returns(user)
        controller.params = ActionController::Parameters.new(project_id: foreign.id)
        assert_nil controller.send(:feature_project)

        controller = Web::Company::Projects::AixleBuilderController.new
        controller.stubs(:current_user).returns(user)
        controller.params = ActionController::Parameters.new(project_id: own.id)
        assert_equal own, controller.send(:feature_project)
      end
    end
  end
end
