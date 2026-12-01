# frozen_string_literal: true

require "test_helper"

class RunnerEnvironmentResourceTest < ActiveSupport::TestCase
  setup do
    @runner = create(:runner, :coder)
  end

  test "an idle environment that holds a session is busy, and names the session and its workspace" do
    environment = create(:runner_environment, :allocated, runner: @runner, state: "idle", external_id: "pool-abc",
                                                          last_heartbeat_at: Time.zone.parse("2026-12-01 10:00"))
    session = create(:runner_session, :holding, environment: environment)

    row = RunnerEnvironmentResource.new(environment.reload).to_h

    assert_equal "idle", row["state"]
    assert row["busy"]
    assert_equal session.id, row["sessionId"]
    assert_equal session.project_id, row["sessionProjectId"]
    assert_equal "https://coder.example.com/@test-user/pool-abc", row["workspaceUrl"]
  end

  test "a failed environment keeps its reason, and an environment whose workspace is gone has no link" do
    failed = create(:runner_environment, :allocated, runner: @runner, state: "failed", state_reason: "The workspace has no systemd",
                                                     external_id: "pool-1")
    gone = create(:runner_environment, :allocated, runner: @runner, state: "gone", external_id: "pool-2")
    pending = create(:runner_environment, :allocated, runner: @runner)

    rows = RunnerEnvironmentResource.new(RunnerEnvironment.where(id: [ failed.id, gone.id, pending.id ]).order(:id)).to_h

    assert_equal [ "failed", "gone", "provisioning" ], rows.pluck("state")
    assert_equal "The workspace has no systemd", rows.first["stateReason"]
    assert_equal [ false, false, false ], rows.pluck("busy")
    assert_not_nil rows.first["workspaceUrl"]
    assert_nil rows.second["workspaceUrl"]
    assert_nil rows.third["workspaceUrl"]
    assert_nil rows.third["sessionId"]
  end
end
