# frozen_string_literal: true

require "test_helper"

class Versions::WorkflowSnapshotTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, company: @company)
    @project = create(:project, company: @company, owner: @user)
    @actor = Versions::Actor.ui(@user)
    @workflow = create(:workflow, scope: @project, name: "Release")
    @build = create(:step, workflow: @workflow, name: "Build", position: 1, instructions: "build it")
    @test = create(:step, workflow: @workflow, name: "Test", position: 2, depends_on_step_ids: [ @build.id ])
    @check = create(:sub_step, step: @build, name: "lint", position: 1)
  end

  test "the snapshot holds live steps with their live sub-steps, in order" do
    create(:step, workflow: @workflow, name: "Gone", position: 3).soft_delete!

    snapshot = Versions::Snapshot.dump(@workflow)

    assert_equal %w[Build Test], snapshot["steps"].pluck("name")
    assert_equal [ @build.id ], snapshot["steps"].second["depends_on_step_ids"]
    assert_equal [ { "id" => @check.id, "name" => "lint", "instructions" => @check.instructions, "position" => 1, "required" => true } ],
                 snapshot["steps"].first["sub_steps"]
  end

  test "the snapshot names only the resources that still exist" do
    kept, deleted = create_list(:repository, 2, scope: @project)
    @workflow.merge_config!("base_repository_ids" => [ deleted.id, kept.id ])
    @build.update!(repository_ids: [ deleted.id, kept.id ])

    deleted.destroy!
    snapshot = Versions::Snapshot.dump(@workflow.reload)

    assert_equal [ kept.id ], snapshot["config"]["base_repository_ids"]
    assert_equal [ kept.id ], snapshot["steps"].first["repository_ids"]
  end

  test "revert brings back deleted steps and sub-steps by id and retires steps added since" do
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "v1") }
    v1 = @workflow.latest_version

    Versions.save!(@workflow, actor: @actor) do
      @test.destroy
      @check.destroy
      @build.update!(instructions: "build it differently")
      create(:step, workflow: @workflow, name: "Deploy", position: 3)
      Positions.reorder!(@workflow.steps, [ @workflow.steps.not_deleted.find_by(name: "Deploy").id, @build.id ])
    end

    Versions.revert!(@workflow, to: v1, actor: @actor)

    live = @workflow.steps.not_deleted.reorder(:position).to_a
    assert_equal [ [ @build.id, "Build" ], [ @test.id, "Test" ] ], live.map { |s| [ s.id, s.name ] }
    assert_equal "build it", live.first.instructions
    assert_equal [ @build.id ], live.second.depends_on_step_ids
    assert_equal [ @check.id ], @build.reload.sub_steps.active.pluck(:id)
    assert @workflow.steps.find_by(name: "Deploy").deleted?
    assert_equal v1.snapshot["steps"], @workflow.reload.latest_version.snapshot["steps"]
  end

  test "a step's reasoning effort is part of its snapshot and comes back on revert" do
    Versions.save!(@workflow, actor: @actor) do
      @build.update!(required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5", reasoning_effort: "high")
    end
    v1 = @workflow.latest_version
    assert_equal "high", v1.snapshot["steps"].first["reasoning_effort"]

    Versions.save!(@workflow, actor: @actor) { @build.update!(reasoning_effort: nil) }
    assert_nil @workflow.latest_version.snapshot["steps"].first["reasoning_effort"]

    Versions.revert!(@workflow, to: v1, actor: @actor)

    assert_equal "high", @build.reload.reasoning_effort
  end

  # Task #324: Cursor CLI stopped taking a level, and versions saved before keep one.
  test "a level the step's runtime no longer takes comes back as none on revert" do
    Versions.save!(@workflow, actor: @actor) do
      @build.update!(required_agent_runtime: "cursor_cli", preferred_model: "composer-2.5")
    end
    v1 = @workflow.latest_version
    steps = v1.snapshot["steps"]
    EntityVersion.where(id: v1.id)
                 .update_all(snapshot: v1.snapshot.merge("steps" => [ steps.first.merge("reasoning_effort" => "low"), *steps.drop(1) ]))
    Versions.save!(@workflow, actor: @actor) { @build.update!(preferred_model: "claude-opus-5-5-low") }

    Versions.revert!(@workflow, to: v1.reload, actor: @actor)

    assert_equal [ "composer-2.5", nil ], [ @build.reload.preferred_model, @build.reasoning_effort ]
  end

  test "a runtime retired since the version was saved comes back as none, with its model and level" do
    Versions.save!(@workflow, actor: @actor) do
      @build.update!(required_agent_runtime: "grok", preferred_model: "grok-build", reasoning_effort: "low")
    end
    v1 = @workflow.latest_version
    steps = v1.snapshot["steps"]
    EntityVersion.where(id: v1.id)
                 .update_all(snapshot: v1.snapshot.merge("steps" => [ steps.first.merge("required_agent_runtime" => "gemini_cli"), *steps.drop(1) ]))
    Versions.save!(@workflow, actor: @actor) { @build.update!(preferred_model: "grok-code") }

    Versions.revert!(@workflow, to: v1.reload, actor: @actor)

    @build.reload
    assert_equal [ nil, nil, nil ], [ @build.required_agent_runtime, @build.preferred_model, @build.reasoning_effort ]
  end

  # A key a snapshot lacks is a column added after that version was saved, so the
  # revert gives it the column's default rather than keeping the row's current value.
  test "reverting to a snapshot without a column restores that column's default" do
    Versions.save!(@workflow, actor: @actor) { @build.update!(required_agent_runtime: "grok") }
    v1 = @workflow.latest_version
    legacy = v1.snapshot.except("description").merge(
      "steps" => v1.snapshot["steps"].map do |step|
        step.except("reasoning_effort", "on_failure", "max_retries")
            .merge("sub_steps" => step["sub_steps"].map { |sub| sub.except("required") })
      end
    )
    EntityVersion.where(id: v1.id).update_all(snapshot: legacy)
    v1.reload

    Versions.save!(@workflow, actor: @actor) do
      @workflow.update!(description: "later")
      @build.update!(required_agent_runtime: "kiro_cli", preferred_model: "claude-opus-5.5", reasoning_effort: "xhigh",
                     on_failure: "skip", max_retries: 3)
      @check.update!(required: false)
    end

    Versions.revert!(@workflow, to: v1, actor: @actor)

    @build.reload
    assert_nil @workflow.reload.description
    assert_equal "grok", @build.required_agent_runtime
    assert_nil @build.preferred_model
    assert_nil @build.reasoning_effort, "a nullable column with no default comes back nil"
    assert_equal "fail", @build.on_failure, "a NOT NULL column comes back as its default"
    assert_equal 0, @build.max_retries
    assert @check.reload.required, "a sub-step column comes back as its default"
  end

  test "reverting to a snapshot without a resource list empties that list" do
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "bare") }
    bare = @workflow.latest_version
    legacy = bare.snapshot.merge("config" => bare.snapshot["config"].except("base_repository_ids"),
                                 "steps" => bare.snapshot["steps"].map { |step| step.except("config_item_ids") })
    EntityVersion.where(id: bare.id).update_all(snapshot: legacy)

    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_repository_ids" => [ create(:repository, scope: @project).id ])
      @build.update!(config_item_ids: [ create(:config_item, scope: @project).id ])
    end

    Versions.revert!(@workflow, to: bare.reload, actor: @actor)

    assert_empty @workflow.reload.base_repository_ids
    assert_empty @build.reload.config_item_ids
  end

  # A project move detaches the integrations that stay with the old company; an older version
  # still names them, and reverting to it must not fail on them.
  test "a revert drops integrations the project no longer owns, in the base list and in a step" do
    own = create(:integration, :coder, :active, company: @company, project: @project)
    foreign = create(:integration, :coder, :active, company: create(:company))
    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_integration_ids" => [ own.id ])
      @build.update!(integration_ids: [ own.id ])
    end
    version = @workflow.latest_version
    snapshot = version.snapshot.deep_dup
    snapshot["config"]["base_integration_ids"] << foreign.id
    snapshot["steps"].first["integration_ids"] << foreign.id
    EntityVersion.where(id: version.id).update_all(snapshot: snapshot)
    version.reload
    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_integration_ids" => [])
      @build.update!(integration_ids: [])
    end

    Versions.revert!(@workflow, to: version, actor: @actor)

    assert_equal [ own.id ], @workflow.reload.base_integration_ids
    assert_equal [ own.id ], @build.reload.integration_ids
  end

  test "AWS roles are recorded, named and restored like the other resource lists" do
    role = create(:aws_oidc_role, name: "prod-diag",
                                  integration: create(:integration, :cloud_access, company: @company, project: @project))
    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_aws_oidc_role_ids" => [ role.id ])
      @build.update!(aws_oidc_role_ids: [ role.id ])
    end
    with_role = @workflow.latest_version

    assert_equal [ role.id ], with_role.snapshot.dig("config", "base_aws_oidc_role_ids")
    assert_equal [ role.id ], with_role.snapshot["steps"].first["aws_oidc_role_ids"]
    assert_equal({ "prod-diag" => false },
                 Versions::ReferenceNames.for_snapshots([ with_role.snapshot ], workflow: @workflow)
                   .fetch("AwsOidcRole").values.to_h { |ref| [ ref[:name], ref[:archived] ] })

    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_aws_oidc_role_ids" => [])
      @build.update!(aws_oidc_role_ids: [])
    end
    Versions.revert!(@workflow, to: with_role, actor: @actor)

    assert_equal [ role.id ], @workflow.reload.base_aws_oidc_role_ids
    assert_equal [ role.id ], @build.reload.aws_oidc_role_ids
  end

  test "pages are recorded, named and restored like the other resource lists" do
    read, edit = %w[Roadmap Release\ notes].map { |title| create(:page, project: @project, title: title) }
    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_page_ids" => [ read.id ], "base_edit_page_ids" => [ edit.id ])
      @build.update!(page_ids: [ read.id ], edit_page_ids: [ edit.id ])
    end
    with_pages = @workflow.latest_version

    assert_equal [ edit.id ], with_pages.snapshot.dig("config", "base_edit_page_ids")
    assert_equal [ read.id ], with_pages.snapshot["steps"].first["page_ids"]
    assert_equal [ edit.id ], with_pages.snapshot["steps"].first["edit_page_ids"]
    assert_equal %w[Release\ notes Roadmap],
                 Versions::ReferenceNames.for_snapshots([ with_pages.snapshot ], workflow: @workflow)
                   .fetch("Page").values.pluck(:name).sort

    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_page_ids" => [], "base_edit_page_ids" => [])
      @build.update!(page_ids: [], edit_page_ids: [])
    end
    Versions.revert!(@workflow, to: with_pages, actor: @actor)

    assert_equal [ read.id ], @workflow.reload.base_page_ids
    assert_equal [ edit.id ], @workflow.base_edit_page_ids
    assert_equal [ read.id ], @build.reload.page_ids
    assert_equal [ edit.id ], @build.edit_page_ids
  end

  test "Google roles are recorded, named and restored like the other resource lists" do
    role = create(:google_role, name: "reports",
                                integration: create(:integration, :cloud_access, company: @company, project: @project))
    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_google_role_ids" => [ role.id ])
      @build.update!(google_role_ids: [ role.id ])
    end
    with_role = @workflow.latest_version

    assert_equal [ role.id ], with_role.snapshot.dig("config", "base_google_role_ids")
    assert_equal [ role.id ], with_role.snapshot["steps"].first["google_role_ids"]
    assert_equal({ "reports" => false },
                 Versions::ReferenceNames.for_snapshots([ with_role.snapshot ], workflow: @workflow)
                   .fetch("GoogleRole").values.to_h { |ref| [ ref[:name], ref[:archived] ] })

    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_google_role_ids" => [])
      @build.update!(google_role_ids: [])
    end
    Versions.revert!(@workflow, to: with_role, actor: @actor)

    assert_equal [ role.id ], @workflow.reload.base_google_role_ids
    assert_equal [ role.id ], @build.reload.google_role_ids
  end

  test "Azure roles are recorded, named and restored like the other resource lists" do
    role = create(:azure_role, name: "ops",
                               integration: create(:integration, :cloud_access, company: @company, project: @project))
    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_azure_role_ids" => [ role.id ])
      @build.update!(azure_role_ids: [ role.id ])
    end
    with_role = @workflow.latest_version

    assert_equal [ role.id ], with_role.snapshot.dig("config", "base_azure_role_ids")
    assert_equal [ role.id ], with_role.snapshot["steps"].first["azure_role_ids"]
    assert_equal({ "ops" => false },
                 Versions::ReferenceNames.for_snapshots([ with_role.snapshot ], workflow: @workflow)
                   .fetch("AzureRole").values.to_h { |ref| [ ref[:name], ref[:archived] ] })

    Versions.save!(@workflow, actor: @actor) do
      @workflow.merge_config!("base_azure_role_ids" => [])
      @build.update!(azure_role_ids: [])
    end
    Versions.revert!(@workflow, to: with_role, actor: @actor)

    assert_equal [ role.id ], @workflow.reload.base_azure_role_ids
    assert_equal [ role.id ], @build.reload.azure_role_ids
  end

  test "revert restores a dependency chain whatever order the steps were saved in" do
    deploy = create(:step, workflow: @workflow, name: "Deploy", position: 3, depends_on_step_ids: [ @test.id ])
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "chain") }
    chain = @workflow.latest_version

    Versions.save!(@workflow, actor: @actor) do
      deploy.update!(depends_on_step_ids: [])
      @test.update!(depends_on_step_ids: [ deploy.id ])
    end

    Versions.revert!(@workflow, to: chain, actor: @actor)

    assert_equal [ @test.id ], deploy.reload.depends_on_step_ids
    assert_equal [ @build.id ], @test.reload.depends_on_step_ids
  end

  test "revert drops references to rows that no longer exist and keeps archived ones" do
    gone = create(:tool, scope: @project)
    archived = create(:tool, scope: @project)
    @build.update!(tool_ids: [ gone.id, archived.id ])
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "with tools") }
    with_tools = @workflow.latest_version

    Versions.save!(@workflow, actor: @actor) { @build.update!(tool_ids: []) }
    gone.tool_results.delete_all
    gone.delete
    archived.soft_delete!

    Versions.revert!(@workflow, to: with_tools, actor: @actor)

    assert_equal [ archived.id ], @build.reload.tool_ids
  end

  # == runner (DESIGN.md §2.4, §3.4) ==

  test "the runner is in the snapshot, and a hosted workflow's snapshot is as it was before runners" do
    runner = create(:runner, company: @company, created_by: @user)

    assert_not Versions::Snapshot.dump(@workflow).key?("runner_id")

    @workflow.update!(runner: runner)
    assert_equal runner.id, Versions::Snapshot.dump(@workflow)["runner_id"]
  end

  test "a step's runner is in the snapshot, and a step on the run's runner has no key" do
    runner = create(:runner, company: @company, created_by: @user)
    @test.update!(runner: runner)

    steps = Versions::Snapshot.dump(@workflow)["steps"]

    assert_not steps.first.key?("runner_id")
    assert_equal runner.id, steps.second["runner_id"]
  end

  test "revert restores a step's runner, and the run's runner for a step that had none" do
    runner = create(:runner, company: @company, created_by: @user)
    Versions.save!(@workflow, actor: @actor) { @test.update!(runner: runner) }
    on_runner = @workflow.latest_version
    Versions.save!(@workflow, actor: @actor) { @test.update!(runner: nil) }
    on_run = @workflow.latest_version

    Versions.revert!(@workflow, to: on_runner, actor: @actor)
    assert_equal runner.id, @test.reload.runner_id

    Versions.revert!(@workflow, to: on_run, actor: @actor)
    assert_nil @test.reload.runner_id
  end

  test "revert restores how a step's sessions run, and the profile's choice for a version that set none" do
    Versions.save!(@workflow, actor: @actor) { @test.update!(interface: "terminal") }
    in_terminal = @workflow.latest_version
    Versions.save!(@workflow, actor: @actor) { @test.update!(interface: nil) }
    by_profile = @workflow.latest_version

    assert_not Versions::Snapshot.dump(@workflow)["steps"].second.key?("interface")

    Versions.revert!(@workflow, to: in_terminal, actor: @actor)
    assert_equal "terminal", @test.reload.interface

    Versions.revert!(@workflow, to: by_profile, actor: @actor)
    assert_nil @test.reload.interface
  end

  test "saving an unchanged hosted workflow over a snapshot from before runners records nothing" do
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "v1") }

    assert_no_difference -> { @workflow.entity_versions.count } do
      Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "v1") }
    end
  end

  test "revert restores the runner, one deleted since included, and hosted for a version that had none" do
    runner = create(:runner, company: @company, created_by: @user)
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "hosted") }
    hosted = @workflow.latest_version
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(runner: runner) }
    on_runner = @workflow.latest_version
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(runner: nil) }
    Runners::Core::Registration.delete_runner!(runner)

    Versions.revert!(@workflow, to: on_runner, actor: @actor)
    assert_equal runner.id, @workflow.reload.runner_id

    Versions.revert!(@workflow, to: hosted, actor: @actor)
    assert_nil @workflow.reload.runner_id
  end

  test "a version restored onto a disabled or revoked runner keeps it" do
    runner = create(:runner, company: @company, created_by: @user)
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(runner: runner) }
    on_runner = @workflow.latest_version
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(runner: nil) }
    Runners::Core::Registration.revoke_runner!(runner)

    Versions.revert!(@workflow, to: on_runner, actor: @actor)

    assert_equal runner.id, @workflow.reload.runner_id
  end

  test "a version whose runner row is gone restores Hosted" do
    runner = create(:runner, company: @company, created_by: @user)
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(runner: runner, description: "on runner") }
    on_runner = @workflow.latest_version
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(runner: nil, description: "hosted") }
    runner.delete

    Versions.revert!(@workflow, to: on_runner, actor: @actor)

    assert_equal [ nil, "on runner" ], [ @workflow.reload.runner_id, @workflow.description ]
  end

  test "a version naming a runner the project can no longer use restores Hosted" do
    other_project = create(:project, company: @company, owner: @user)
    foreign = create(:runner, company: @company, project: other_project, created_by: @user)
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "stale") }
    stale = @workflow.latest_version
    EntityVersion.where(id: stale.id).update_all(snapshot: stale.snapshot.merge("runner_id" => foreign.id))
    Versions.save!(@workflow, actor: @actor) { @workflow.update!(description: "now") }

    Versions.revert!(@workflow, to: stale.reload, actor: @actor)

    assert_equal [ nil, "stale" ], [ @workflow.reload.runner_id, @workflow.description ]
  end
end
