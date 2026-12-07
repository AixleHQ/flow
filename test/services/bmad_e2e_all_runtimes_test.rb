# frozen_string_literal: true

require "test_helper"

# A whole session assembly with BMAD on, for every agent runtime, on a FakeRuntime:
# the install the container runs, the context file the agent reads, and what is
# recorded on the session.
class BmadE2eAllRuntimesTest < ActiveSupport::TestCase
  AGENT_RUNTIMES = {
    "claude_code" => { tool: "claude-code", skills_dir: ".claude/skills", context_path: "/home/claude/.claude/CLAUDE.md" },
    "cursor_cli" => { tool: "cursor", skills_dir: ".agents/skills", context_path: "/workspace/AGENTS.md" },
    "codex" => { tool: "codex", skills_dir: ".agents/skills", context_path: "/workspace/AGENTS.md" },
    "gemini_cli" => { tool: "gemini-cli", skills_dir: ".agents/skills", context_path: "/home/gemini/.gemini/GEMINI.md" },
    "grok" => { tool: "claude-code", skills_dir: ".claude/skills", context_path: "/home/grok/.grok/rules/aixle-session-context.md" },
    "kiro_cli" => { tool: "kiro-cli", skills_dir: ".kiro/skills", context_path: "/home/kiro/.kiro/steering/aixle-session-context.md" },
    "copilot_cli" => { tool: "github-copilot", skills_dir: ".agents/skills", context_path: "/home/copilot/.copilot/copilot-instructions.md" }
  }.freeze

  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company, name: "Maria Garcia")
    @project = create(:project, company: @company, owner: @user)
    Settings.github.stubs(:read_token).returns(nil)
  end

  test "every runtime installs and sets up BMAD 7 and tells the agent where its skills are" do
    AGENT_RUNTIMES.each do |agent_type, spec|
      session = create_bmad_session(agent_type)
      runtime = assemble(session, agent_type)

      install = install_script(runtime)
      assert_includes install, "--tools #{spec[:tool]} ", agent_type
      assert_includes install, "uv run --no-cache /workspace/#{spec[:skills_dir]}/bmad/scripts/setup.py", agent_type

      context = runtime.fs[spec[:context_path]].to_s
      assert_includes context, "<bmad-method", agent_type
      assert_includes context, "BMAD Method 7.2.1 is installed", agent_type
      assert_includes context, "/workspace/#{spec[:skills_dir]}/bmad-*", agent_type

      metadata = session.reload.context_metadata
      assert_equal "success", metadata["bmad_install_status"], agent_type
      assert_equal "7.2.1", metadata["bmad_version"], agent_type
      assert_includes runtime.fs["/var/log/context.log"], "bmad_method", agent_type
    end
  end

  test "every runtime of a project pinned to BMAD 6 installs 6.11.0 and is told about its 6.x layout" do
    @project.update!(bmad_version: Project::BMAD_LEGACY_VERSION)

    AGENT_RUNTIMES.each do |agent_type, spec|
      runtime = assemble(create_bmad_session(agent_type), agent_type)

      assert_includes install_script(runtime), "npx -y bmad-method@6.11.0 install", agent_type
      assert_includes runtime.fs[spec[:context_path]].to_s, "/workspace/_bmad/core/config.yaml", agent_type
    end
  end

  test "a failed install leaves the session running without the BMAD section" do
    AGENT_RUNTIMES.each do |agent_type, spec|
      session = create_bmad_session(agent_type)
      runtime = ContainerRuntime::FakeRuntime.new(agent_type: agent_type)
      runtime.answer_exec("bmad-method@", stderr: "npm ERR! 404", exit_code: 1)

      assert_nothing_raised { SessionContextService.new("ctr-e2e", session, runtime: runtime).assemble }

      assert_equal "failed", session.reload.context_metadata["bmad_install_status"], agent_type
      refute_includes runtime.fs[spec[:context_path]].to_s, "<bmad-method", agent_type
    end
  end

  private

  def create_bmad_session(agent_type)
    create(:terminal_session, user: @user, project: @project, agent_type: agent_type, session_type: "agent_session",
                              mode: "interactive", session_config: { "bmad_enabled" => true })
  end

  def assemble(session, agent_type)
    runtime = ContainerRuntime::FakeRuntime.new(agent_type: agent_type)
    SessionContextService.new("ctr-e2e", session, runtime: runtime).assemble
    runtime
  end

  def install_script(runtime)
    runtime.execs.find { |cmd| cmd[0] == "sh" && cmd[2].to_s.include?("bmad-method@") }&.dig(2).to_s
  end
end
