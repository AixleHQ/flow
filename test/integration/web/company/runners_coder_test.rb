# frozen_string_literal: true

require "test_helper"

# A `coder` company runner from its settings tab (docs/design/agent-runtimes/runner-coder.md §12):
# the integrations the form offers, the creation on one of them, the Environments section and
# its two actions. The scope rules are DESIGN.md §2.6: a company runner takes a company-wide
# integration only.
class Web::Company::RunnersCoderTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_company_authz_personas
    resolve_hosts_publicly!
    FeatureFlag.find_or_create_by!(key: "external_runners").overrides.create!(company: @company, enabled: true, reason: "test")
    @integration = create(:integration, :coder, :active, company: @company, connected_by: @admin, name: "Shared Coder")
    @coder = FakeCoder.new(@integration)
    stub_request(:get, "#{@integration.coder_url}/api/v2/users/me")
      .to_return(status: 200, body: { id: "u1", username: "svc", email: "svc@example.com" }.to_json,
                 headers: { "Content-Type" => "application/json" })
  end

  teardown { teardown_authz }

  def coder_params(**overrides)
    { runner: { name: "Cloud", runner_type: "coder", max_concurrency: 2, integration_id: @integration.id }.merge(overrides) }
  end

  test "the index offers the active company-wide Coder integrations, and the coder type" do
    create(:integration, :coder, :active, company: @company, connected_by: @admin, project: create(:project, company: @company, owner: @owner), name: "A project's")
    create(:integration, :coder, company: @company, connected_by: @admin, name: "Inactive")
    create(:integration, :coder, :active, company: create(:company), name: "Another company's")
    sign_in_as(@admin)

    get company_settings_runners_path

    assert_inertia_props do |props|
      props[:integrations].pluck(:name) == [ "Shared Coder" ] &&
        props[:runnerTypes].pluck(:runnerType).include?("coder")
    end
  end

  test "an admin creates a coder runner on an integration: fresh, with its first health check" do
    sign_in_as(@admin)

    assert_difference -> { Runner.count }, 1 do
      post company_settings_runners_path, params: coder_params, as: :json
    end

    runner = @company.runners.find_by!(name: "Cloud")
    assert_redirected_to company_settings_runner_path(runner)
    assert_equal @integration, runner.integration
    assert_equal "fresh", runner.reuse_policy
    assert runner.provisioned?
    assert_equal "connected", runner.status
  end

  test "a runner whose integration cannot be reached is saved, unreachable, with the reason" do
    @integration.update!(status: :error, settings: @integration.settings.merge("error" => "token revoked"))
    sign_in_as(@admin)

    post company_settings_runners_path, params: coder_params, as: :json

    runner = @company.runners.find_by!(name: "Cloud")
    assert_equal "unreachable", runner.status
    assert_match(/Shared Coder.*in error: token revoked/, runner.status_reason)
  end

  test "a company runner is refused another company's integration, a project's, and none" do
    project_integration = create(:integration, :coder, :active, company: @company, connected_by: @admin,
                                                               project: create(:project, company: @company, owner: @owner))
    foreign = create(:integration, :coder, :active, company: @foreign_company)
    sign_in_as(@admin)

    assert_no_difference -> { Runner.count } do
      [ project_integration, foreign ].each do |integration|
        post company_settings_runners_path, params: coder_params(integration_id: integration.id), as: :json
        assert_predicate Array(session["inertia_errors"][:integration]), :any?
      end
      post company_settings_runners_path, params: coder_params(integration_id: nil), as: :json
      assert_predicate Array(session["inertia_errors"][:integration]), :any?
    end
  end

  test "a coder runner takes no other reuse policy" do
    sign_in_as(@admin)

    assert_no_difference -> { Runner.count } do
      post company_settings_runners_path, params: coder_params(reuse_policy: "reuse"), as: :json
    end
    assert_includes Array(session["inertia_errors"][:reuse_policy]), "must be fresh on a coder runner"
  end

  test "an update that changes the integration is refused, and the other fields still save" do
    other = create(:integration, :coder, :active, company: @company, connected_by: @admin, name: "Other")
    runner = create(:runner, :coder, company: @company, created_by: @admin, integration: @integration, name: "Cloud")
    sign_in_as(@admin)

    patch company_settings_runner_path(runner), params: { runner: { name: "Renamed", integration_id: other.id } }, as: :json
    assert_equal @integration, runner.reload.integration
    assert_equal "Cloud", runner.name

    patch company_settings_runner_path(runner), params: { runner: { name: "Renamed" } }, as: :json
    assert_equal "Renamed", runner.reload.name
    assert_equal @integration, runner.integration
  end

  test "the page lists a coder runner's environments with the session, the workspace and the integration" do
    runner = create(:runner, :coder, company: @company, created_by: @admin, integration: @integration, name: "Cloud")
    environment = create(:runner_environment, :allocated, runner: runner, state: "idle", external_id: "pool-abc12345",
                                                          last_heartbeat_at: 5.seconds.ago)
    session = create(:runner_session, :holding, environment: environment)
    sign_in_as(@admin)

    get company_settings_runner_path(runner)

    assert_inertia_props do |props|
      row = props[:environments].sole
      props[:machines] == [] && props[:runner][:integration][:name] == "Shared Coder" &&
        row[:id] == environment.id && row[:state] == "idle" && row[:busy] == true && row[:sessionId] == session.id &&
        row[:workspaceUrl] == "https://coder.example.com/@test-user/pool-abc12345"
    end
  end

  test "a manual runner's page keeps its machines and has no environments" do
    runner = create(:runner, company: @company, created_by: @admin)
    machine = create(:runner_environment, runner: runner)
    sign_in_as(@admin)

    get company_settings_runner_path(runner)

    assert_inertia_props { |props| props[:machines].pluck(:id) == [ machine.id ] && props[:environments] == [] }
  end

  test "Revoke ends an environment and deletes its workspace" do
    runner = create(:runner, :coder, company: @company, created_by: @admin, integration: @integration, name: "Cloud")
    @coder.add("pool-abc12345")
    environment = create(:runner_environment, :allocated, runner: runner, state: "idle", external_id: "pool-abc12345")
    hold_workspace(environment, "pool-abc12345")
    sign_in_as(@admin)

    post revoke_company_settings_runner_machine_path(runner, environment)

    assert_redirected_to company_settings_runner_path(runner)
    assert_match(/workspace is deleted/, flash[:notice])
    assert_includes @coder.deleted, "pool-abc12345"
    assert_equal "tearing_down", environment.reload.state
  end

  test "Rebuild deletes the workspace of an environment that holds no session" do
    runner = create(:runner, :coder, company: @company, created_by: @admin, integration: @integration, name: "Cloud")
    @coder.add("pool-abc12345")
    environment = create(:runner_environment, :allocated, runner: runner, state: "idle", external_id: "pool-abc12345")
    hold_workspace(environment, "pool-abc12345")
    sign_in_as(@admin)

    post rebuild_company_settings_runner_machine_path(runner, environment)

    assert_match(/being rebuilt/, flash[:notice])
    assert_includes @coder.deleted, "pool-abc12345"
    assert_equal "tearing_down", environment.reload.state
  end

  test "Rebuild refuses an environment that holds a session, and a manual machine" do
    runner = create(:runner, :coder, company: @company, created_by: @admin, integration: @integration, name: "Cloud")
    busy = create(:runner_environment, :allocated, runner: runner, state: "idle", external_id: "pool-abc12345")
    create(:runner_session, :holding, environment: busy)
    manual = create(:runner_environment, runner: create(:runner, company: @company, created_by: @admin))
    sign_in_as(@admin)

    post rebuild_company_settings_runner_machine_path(runner, busy)
    assert_match(/holds a session/, flash[:alert])
    assert_equal "idle", busy.reload.state

    post rebuild_company_settings_runner_machine_path(manual.runner, manual)
    assert_match(/cannot be rebuilt/, flash[:alert])
    assert_equal "registered", manual.reload.state
  end

  test "only a company admin rebuilds an environment; a project's runner is not found from here" do
    runner = create(:runner, :coder, company: @company, created_by: @admin, integration: @integration, name: "Cloud")
    environment = create(:runner_environment, :allocated, runner: runner, state: "failed", state_reason: "boom")
    project_runner = create(:runner, :coder, :project_runner, company: @company, created_by: @admin, integration: @integration)
    other = create(:runner_environment, :allocated, runner: project_runner, state: "failed", state_reason: "boom")

    sign_in_as(@owner)
    post rebuild_company_settings_runner_machine_path(runner, environment)
    assert_response :redirect
    assert_equal AuthorizationMatrix::DENIAL_ALERT, flash[:alert]
    assert_equal "failed", environment.reload.state

    sign_in_as(@admin)
    post rebuild_company_settings_runner_machine_path(project_runner, other)
    assert_response :not_found
    assert_equal "failed", other.reload.state
  end

  private

  # What the allocator leaves on a workspace a runner's environment holds.
  def hold_workspace(environment, name)
    Coder::Infrastructure::LockService.new(@integration)
                                      .acquire(workspace_name: name, workspace_id: "id-#{name}", holder: Coder::Holder.environment(environment.id))
  end
end
