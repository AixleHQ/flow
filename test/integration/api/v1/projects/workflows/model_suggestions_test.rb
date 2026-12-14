# frozen_string_literal: true

require "test_helper"

class Api::V1::Projects::Workflows::ModelSuggestionsTest < ActionDispatch::IntegrationTest
  setup do
    Rails.stubs(:cache).returns(ActiveSupport::Cache::MemoryStore.new)
    @company = create(:company)
    @owner = create(:user, :admin, :onboarding_completed, company: @company, password: AuthHelper::TEST_PASSWORD)
    @project = create(:project, company: @company, owner: @owner)
    @workflow = create(:workflow, scope: @project, name: "Release")
    credential = create(:agent_credential, user: @owner, company: @company, agent_type: "claude_code")
    Rails.cache.write(credential.models_cache_key, %w[claude-haiku-5-5 claude-sonnet-5-5 claude-opus-5-5]
      .map { |id| { model_id: id, display_name: id } })
    @classifier = FakeModelClassifier.new.rate_as(/Implement/, difficulty: 1.8, needs: { code_write: 0.9, autonomy: 0.9 })
    ModelSuggestions::Classifier.stubs(:build).returns(@classifier)
    sign_in_as(@owner)
  end

  def suggest(steps)
    post api_v1_project_workflow_model_suggestions_path(@project, @workflow),
         params: { aggregate: { name: "Release", description: "", steps: steps } }, as: :json
  end

  test "rates the editor's unsaved steps and suggests a model per step for each connected runtime" do
    Settings.model_suggestions.stubs(:jev_api_key).returns("jev-key")

    suggest([ { key: "new-1", name: "Implement", instructions: "Implement the change", preferred_model: "claude-sonnet-5-5" },
              { key: "new-2", name: "Notify", instructions: "Post a summary" } ])

    assert_response :success
    body = response.parsed_body
    assert_equal [ "hard", "simple" ], body["steps"].pluck("rung")
    picks = body["runtimes"].sole["picks"]
    assert_equal({ "new-1" => "claude-opus-5-5", "new-2" => "claude-haiku-5-5" }, picks.transform_values { |p| p["modelId"] })
    assert_equal "claude-sonnet-5.5", body["modelKeys"]["claude-sonnet-5-5"]
    assert_equal 2, @classifier.texts.size
    assert_equal 0, @workflow.steps.count, "a suggestion changes nothing"
  end

  test "is not there on a deployment without a classifier key" do
    Settings.model_suggestions.stubs(:jev_api_key).returns("")

    suggest([ { key: "new-1", name: "Implement" } ])

    assert_response :not_found
    assert_empty @classifier.texts
  end
end
