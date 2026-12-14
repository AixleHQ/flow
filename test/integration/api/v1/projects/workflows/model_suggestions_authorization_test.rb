# frozen_string_literal: true

require "test_helper"

# Policy (Api::V1::Projects::Workflows::ModelSuggestionsPolicy): create? => project_writable?
class Api::V1::Projects::Workflows::ModelSuggestionsAuthorizationTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    @workflow = create(:workflow, scope: @project)
    Settings.model_suggestions.stubs(:jev_api_key).returns("jev-key")
    ModelSuggestions::Classifier.stubs(:build).returns(FakeModelClassifier.new)
  end

  teardown { teardown_authz }

  test "create is a project write" do
    assert_project_write(transport: :api) do
      post api_v1_project_workflow_model_suggestions_path(@project, @workflow),
           params: { aggregate: { name: @workflow.name, steps: [] } }, as: :json
    end
  end
end
