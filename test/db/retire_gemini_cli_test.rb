# frozen_string_literal: true

require "test_helper"
require Rails.root.join("db/migrate/20261228132732_retire_gemini_cli")

class RetireGeminiCliTest < ActiveSupport::TestCase
  setup do
    @user = create(:user, :with_company)
    @membership = @user.company_memberships.first
    @project = create(:project, owner: @user, company: @membership.company)
    @workflow = create(:workflow, scope: @project)
  end

  def migrate
    migration = RetireGeminiCli.new
    migration.suppress_messages { migration.up }
  end

  test "a step pinned to Gemini CLI loses the runtime, its model and its level; other steps keep theirs" do
    pinned = create(:step, workflow: @workflow)
    pinned.update_columns(required_agent_runtime: "gemini_cli", preferred_model: "gemini-3-pro", reasoning_effort: "low")
    other = create(:step, workflow: @workflow, required_agent_runtime: "claude_code", preferred_model: "claude-opus-5",
                          reasoning_effort: "high")

    migrate

    assert_equal [ nil, nil, nil ], pinned.reload.values_at(:required_agent_runtime, :preferred_model, :reasoning_effort)
    assert_predicate pinned, :valid?
    assert_equal %w[claude_code claude-opus-5 high],
                 other.reload.values_at(:required_agent_runtime, :preferred_model, :reasoning_effort)
  end

  test "an unfinished run gives up the runtime and the model picked for it; a finished one keeps its record" do
    context = { "requested_model" => "gemini-3-pro", "note" => "kept" }
    running = create(:workflow_run, :running, workflow: @workflow, project: @project, user: @user,
                                              agent_runtime: "gemini_cli", shared_context: context)
    failed = create(:workflow_run, :failed, workflow: @workflow, project: @project, user: @user,
                                            agent_runtime: "gemini_cli", shared_context: context)

    migrate

    assert_equal [ nil, { "note" => "kept" } ], [ running.reload.agent_runtime, running.shared_context ]
    assert_equal [ "gemini_cli", context ], [ failed.reload.agent_runtime, failed.shared_context ]
  end

  test "connections and places in the runtime order go, and past sessions stay on Gemini CLI" do
    gemini = create(:agent_credential, user: @user, company: @membership.company, agent_type: "codex")
    gemini.update_columns(agent_type: "gemini_cli")
    claude = create(:agent_credential, user: @user, company: @membership.company, agent_type: "claude_code")
    @membership.update_columns(runtime_order: %w[gemini_cli claude_code], selected_agents: %w[claude_code gemini_cli])
    session = create(:terminal_session, :agent_session, user: @user, project: @project, state: "finished")
    session.update_columns(agent_type: "gemini_cli")

    migrate

    assert_equal [ claude ], AgentCredential.where(user: @user).to_a
    assert_equal [ %w[claude_code], %w[claude_code] ], @membership.reload.values_at(:runtime_order, :selected_agents)
    assert_predicate @membership, :valid?
    assert_equal "gemini_cli", session.reload.agent_type
  end
end
