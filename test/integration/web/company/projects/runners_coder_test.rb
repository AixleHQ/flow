# frozen_string_literal: true

require "test_helper"

# A `coder` runner on a project's runners page (docs/design/agent-runtimes/runner-coder.md §12).
# A project's own runner may use a Coder integration of its project or a company-wide one
# (DESIGN.md §2.6), and the integration lookup is the one of the form.
class Web::Company::Projects::RunnersCoderTest < ActionDispatch::IntegrationTest
  include AuthorizationMatrix

  setup do
    setup_project_authz_personas
    resolve_hosts_publicly!
    FeatureFlag.find_or_create_by!(key: "external_runners").overrides.create!(company: @company, enabled: true, reason: "test")
    @own_integration = create(:integration, :coder, :active, company: @company, connected_by: @owner, project: @project, name: "Project Coder")
    @shared_integration = create(:integration, :coder, :active, company: @company, connected_by: @admin, name: "Shared Coder")
    @coder = FakeCoder.new(@own_integration)
    stub_request(:get, "#{@own_integration.coder_url}/api/v2/users/me")
      .to_return(status: 200, body: { id: "u1", username: "svc", email: "svc@example.com" }.to_json,
                 headers: { "Content-Type" => "application/json" })
  end

  teardown { teardown_authz }

  def coder_params(**overrides)
    { runner: { name: "Cloud", runner_type: "coder", max_concurrency: 1, integration_id: @own_integration.id }.merge(overrides) }
  end

  test "the form offers the project's own active integrations and the company's, not another project's" do
    other_project = create(:project, company: @company, owner: @owner)
    create(:integration, :coder, :active, company: @company, connected_by: @owner, project: other_project, name: "Elsewhere")
    create(:integration, :coder, company: @company, connected_by: @owner, project: @project, name: "Inactive")
    sign_in_as(@owner)

    get company_project_runners_path(@project)

    assert_inertia_props { |props| props[:integrations].pluck(:name) == [ "Project Coder", "Shared Coder" ] }
  end

  test "the owner creates a coder runner on the project's integration or a company-wide one" do
    sign_in_as(@owner)

    post company_project_runners_path(@project), params: coder_params, as: :json
    post company_project_runners_path(@project), params: coder_params(name: "Shared", integration_id: @shared_integration.id), as: :json

    runners = @project.runners.where(runner_type: "coder").order(:name)
    assert_equal [ "Cloud", "Shared" ], runners.map(&:name)
    assert_equal [ @own_integration, @shared_integration ], runners.map(&:integration)
    assert(runners.all? { |runner| runner.reuse_policy == "fresh" && runner.connected? })
  end

  test "a project runner is refused another project's integration and another company's" do
    elsewhere = create(:integration, :coder, :active, company: @company, connected_by: @owner,
                                                     project: create(:project, company: @company, owner: @owner))
    foreign = create(:integration, :coder, :active, company: @foreign_company)
    sign_in_as(@owner)

    assert_no_difference -> { Runner.count } do
      [ elsewhere, foreign ].each do |integration|
        post company_project_runners_path(@project), params: coder_params(integration_id: integration.id), as: :json
        assert_predicate Array(session["inertia_errors"][:integration]), :any?
      end
    end
  end

  test "an update does not change the integration, and the model refuses a change" do
    runner = create(:runner, :coder, company: @company, project: @project, created_by: @owner, integration: @own_integration)
    sign_in_as(@owner)

    patch company_project_runner_path(@project, runner),
          params: { runner: { name: "Renamed", integration_id: @shared_integration.id } }, as: :json

    assert_equal [ "Renamed", @own_integration ], [ runner.reload.name, runner.integration ]
    runner.integration = @shared_integration
    assert_not runner.valid?
    assert_includes runner.errors[:integration], "cannot be changed after the runner is created"
  end

  test "the owner rebuilds and revokes an environment, and a collaborator cannot" do
    runner = create(:runner, :coder, company: @company, project: @project, created_by: @owner, integration: @own_integration)
    @coder.add("pool-1")
    @coder.add("pool-2")
    first = create(:runner_environment, :allocated, runner: runner, state: "idle", external_id: "pool-1")
    second = create(:runner_environment, :allocated, runner: runner, state: "idle", external_id: "pool-2")
    [ [ first, "pool-1" ], [ second, "pool-2" ] ].each do |environment, name|
      Coder::Infrastructure::LockService.new(@own_integration)
                                        .acquire(workspace_name: name, workspace_id: "id-#{name}", holder: Coder::Holder.environment(environment.id))
    end

    sign_in_as(@collaborator)
    post rebuild_company_project_runner_machine_path(@project, runner, first)
    assert_equal AuthorizationMatrix::DENIAL_ALERT, flash[:alert]
    assert_equal "idle", first.reload.state

    sign_in_as(@owner)
    post rebuild_company_project_runner_machine_path(@project, runner, first)
    post revoke_company_project_runner_machine_path(@project, runner, second)

    assert_equal [ "pool-1", "pool-2" ], @coder.deleted.sort
    assert_equal %w[tearing_down tearing_down], [ first, second ].map { |environment| environment.reload.state }
  end

  test "an environment of a company runner is not rebuilt from a project page" do
    runner = create(:runner, :coder, company: @company, created_by: @admin, integration: @shared_integration)
    environment = create(:runner_environment, :allocated, runner: runner, state: "failed", state_reason: "boom")
    sign_in_as(@owner)

    post rebuild_company_project_runner_machine_path(@project, runner, environment)

    assert_response :not_found
    assert_equal "failed", environment.reload.state
  end
end
