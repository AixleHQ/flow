# frozen_string_literal: true

require "test_helper"

class BmadMethodInjectorTest < ActiveSupport::TestCase
  setup do
    @company = create(:company)
    @user = create(:user, :admin, company: @company, preferred_agent_language: "en", name: "John Doe")
    @project = create(:project, company: @company, owner: @user, name: "Acme Portal")
    @runtime = ContainerRuntime::FakeRuntime.new
    Settings.github.stubs(:read_token).returns(nil)
  end

  # ====================================================================
  # The 7.x install
  # ====================================================================

  test "installs each agent runtime with its installer tool id and sets BMAD up from that runtime's skills folder" do
    expected = {
      "claude_code" => [ "claude-code", ".claude/skills" ],
      "cursor_cli" => [ "cursor", ".agents/skills" ],
      "codex" => [ "codex", ".agents/skills" ],
      "gemini_cli" => [ "gemini-cli", ".agents/skills" ],
      "antigravity_cli" => [ "antigravity-cli", ".agents/skills" ],
      "grok" => [ "claude-code", ".claude/skills" ],
      "kiro_cli" => [ "kiro-cli", ".kiro/skills" ],
      "copilot_cli" => [ "github-copilot", ".agents/skills" ]
    }

    expected.each do |agent_type, (tool, skills_dir)|
      script = install_script_for(build_bmad_session(agent_type: agent_type))

      assert_includes script, "--tools #{tool} ", agent_type
      assert_includes script, "uv run --no-cache /workspace/#{skills_dir}/bmad/scripts/setup.py --project-root /workspace " \
                              "--skill /workspace/#{skills_dir}/bmad --root /workspace/#{skills_dir} --module-answers ", agent_type
    end
  end

  test "installs the pinned release headlessly without a 6.x flag the 7.x installer refuses" do
    script = install_script_for(build_bmad_session(agent_type: "claude_code"))

    assert_includes script, "npx -y bmad-method@7.2.1 install --directory /workspace " \
                            "--modules core-tools#v7.2.1,method#v7.2.1 --tools claude-code --yes --no-telemetry"
    %w[--user-name --communication-language --document-output-language --output-folder].each do |flag|
      refute_includes script, flag
    end
  end

  test "maps v6 module codes onto their 7.x modules, drops wds, and leaves external modules on their own tags" do
    session = build_bmad_session(agent_type: "claude_code", bmad_modules: %w[bmm cis bmb wds tea])

    assert_equal %w[core-tools method creative toolsmith tea], BmadMethodInjector.modules_for(session)
    assert_includes install_script_for(session),
                    "--modules core-tools#v7.2.1,method#v7.2.1,creative#v7.2.1,toolsmith#v7.2.1,tea "
  end

  test "installs core-tools alone when the session asks for no modules" do
    session = build_bmad_session(agent_type: "claude_code", bmad_modules: [])

    assert_includes install_script_for(session), "--modules core-tools#v7.2.1 "
  end

  # Written after setup, the default `_bmad-output/` folder already exists by the time
  # Flow's output folder takes over.
  test "writes Flow's config layer before setup runs and the answers file after the installer" do
    script = install_script_for(build_bmad_session(agent_type: "claude_code"))

    installer = script.index("npx -y bmad-method@")
    answers = script.index(%r{' > /tmp/\.aixle-bmad-answers-\h+\.toml\n})
    custom = script.index("' > /workspace/_bmad/custom/config.toml\n")
    setup = script.index("uv run --no-cache ")

    assert script.start_with?("set -e\n")
    assert_operator installer, :<, answers
    assert_operator answers, :<, setup
    assert_operator custom, :<, setup
    assert_match %r{\nrm -f /tmp/\.aixle-bmad-answers-\h+\.toml\z}, script
  end

  test "points BMAD's output folder at /workspace/outputs and names the project, quoted for TOML and the shell" do
    @project.update!(name: %(O'Brien "Beta"))
    script = install_script_for(build_bmad_session(agent_type: "claude_code"))

    assert_includes script, %(output_folder = "{project-root}/outputs")
    assert_includes script, %(project_name = "O'\\''Brien \\"Beta\\"")
  end

  test "answers the setup questions of the default modules" do
    script = install_script_for(build_bmad_session(agent_type: "claude_code"))

    assert_includes script, %([modules."core-tools"]\n"design_system" = "")
    assert_includes script, %([modules."method"]\n"repo_topology" = "monorepo")
  end

  # The install pulls modules over the network and routinely outruns the runtime's
  # default exec read timeout.
  test "gives the install exec INSTALL_TIMEOUT" do
    inject(build_bmad_session(agent_type: "claude_code"))

    install = @runtime.execs.index { |cmd| cmd.join(" ").include?("bmad-method@") }
    assert_equal 180, @runtime.exec_options[install][:timeout]
  end

  test "records a successful install with the version it installed" do
    session = build_bmad_session(agent_type: "claude_code")
    session.update_column(:context_metadata, { "built_at" => "earlier" })

    inject(session)

    metadata = session.reload.context_metadata
    assert_equal "success", metadata["bmad_install_status"]
    assert_equal "7.2.1", metadata["bmad_version"]
    assert_nil metadata["bmad_install_error"]
    assert_equal "earlier", metadata["built_at"]
  end

  # ====================================================================
  # A project pinned to BMAD 6
  # ====================================================================

  test "a project pinned to BMAD 6 keeps the 6.11.0 install with its own tool ids, modules and flags" do
    @project.update!(bmad_version: Project::BMAD_LEGACY_VERSION)
    @user = create(:user, :admin, company: @company, preferred_agent_language: "ru", name: "John Doe")
    session = build_bmad_session(agent_type: "gemini_cli")

    script = install_script_for(session)

    assert_equal "npx -y bmad-method@6.11.0 install --directory /workspace --tools gemini --modules bmm,wds " \
                 "--user-name John_Doe --communication-language Russian --document-output-language English " \
                 "--output-folder outputs --yes", script
    assert_equal "6.11.0", session.reload.context_metadata["bmad_version"]
  end

  test "a project pinned to BMAD 6 passes the session's module codes through unchanged" do
    @project.update!(bmad_version: Project::BMAD_LEGACY_VERSION)
    session = build_bmad_session(agent_type: "kiro_cli", bmad_modules: %w[bmm cis])

    assert_equal %w[bmm cis], BmadMethodInjector.modules_for(session)
    assert_includes install_script_for(session), "--tools kiro --modules bmm,cis "
  end

  # ====================================================================
  # Failures leave the session running without BMAD
  # ====================================================================

  test "records a failed install with the installer's stdout explanation next to npm's stderr" do
    session = build_bmad_session(agent_type: "claude_code")
    @runtime.answer_exec("bmad-method@",
                         stdout: "Could not clone 'method' (GitHub API 403: API rate limit exceeded).",
                         stderr: "npm warn deprecated glob@11.1.0", exit_code: 1)

    assert_nothing_raised { inject(session) }

    metadata = session.reload.context_metadata
    assert_equal "failed", metadata["bmad_install_status"]
    assert_includes metadata["bmad_install_error"], "BMAD install failed with exit code 1"
    assert_includes metadata["bmad_install_error"], "rate limit exceeded"
    assert_includes metadata["bmad_install_error"], "npm warn deprecated"
  end

  test "reports no output captured when the install fails silently" do
    session = build_bmad_session(agent_type: "claude_code")
    @runtime.answer_exec("bmad-method@", exit_code: 127)

    inject(session)

    assert_includes session.reload.context_metadata["bmad_install_error"], "no output captured"
  end

  test "records a timed-out install" do
    session = build_bmad_session(agent_type: "claude_code")
    @runtime.raise_on_exec("bmad-method@", error: Timeout::Error.new)

    assert_nothing_raised { inject(session) }

    metadata = session.reload.context_metadata
    assert_equal "failed", metadata["bmad_install_status"]
    assert_equal "Installation timed out after 180s", metadata["bmad_install_error"]
  end

  test "records an install the container could not run" do
    session = build_bmad_session(agent_type: "claude_code")
    @runtime.raise_on_exec("bmad-method@", error: Errno::ENOENT.new("npx"))

    inject(session)

    metadata = session.reload.context_metadata
    assert_equal "failed", metadata["bmad_install_status"]
    assert_includes metadata["bmad_install_error"], "npx"
  end

  test "records a failure for an agent type BMAD has no tool for" do
    session = build_bmad_session(agent_type: nil, session_type: "workflow_step")

    assert_nothing_raised { inject(session) }

    assert_equal "failed", session.reload.context_metadata["bmad_install_status"]
  end

  test "a cancelled activity propagates instead of being recorded as a failed install" do
    session = build_bmad_session(agent_type: "claude_code")
    @runtime.raise_on_exec("bmad-method@", error: Temporalio::Error::CanceledError.new("Activity canceled"))

    assert_raises(Temporalio::Error::CanceledError) { inject(session) }

    assert_nil session.reload.context_metadata.to_h["bmad_install_status"]
  end

  # ====================================================================
  # GitHub read token
  # ====================================================================

  # Through a 0600 file, never in the command (argv, and the Kubernetes exec request).
  test "hands the public read token to the install through a 0600 file it deletes" do
    Settings.github.stubs(:read_token).returns("ghp_public_read")
    session = build_bmad_session(agent_type: "claude_code")

    script = install_script_for(session)

    token_path = @runtime.written_paths.find { |path| path.start_with?("/tmp/.aixle-gh-read-") }
    assert_equal "ghp_public_read", @runtime.fs[token_path]
    assert_equal 0o600, @runtime.file_attributes(token_path)[:mode]
    assert script.start_with?(%(GITHUB_TOKEN="$(cat #{token_path})"; rm -f #{token_path}; export GITHUB_TOKEN; set -e\n))
    refute_includes script, "ghp_public_read"
    assert_includes @runtime.execs, [ "sh", "-c", "rm -f #{token_path}" ]
  end

  test "runs the install unauthenticated when the read token is absent or blank" do
    [ nil, "   " ].each do |token|
      Settings.github.stubs(:read_token).returns(token)
      @runtime = ContainerRuntime::FakeRuntime.new

      refute_includes install_script_for(build_bmad_session(agent_type: "claude_code")), "GITHUB_TOKEN"
    end
  end

  test "redacts the token from a failure reason that echoes it back" do
    Settings.github.stubs(:read_token).returns("ghp_secret_value")
    session = build_bmad_session(agent_type: "claude_code")
    @runtime.answer_exec("bmad-method@", stdout: "bad credentials for ghp_secret_value", exit_code: 1)

    inject(session)

    error = session.reload.context_metadata["bmad_install_error"]
    refute_includes error, "ghp_secret_value"
    assert_includes error, "[REDACTED]"
  end

  # ====================================================================
  # VS Code hides what BMAD installed
  # ====================================================================

  test "hides BMAD's folders in a new VS Code settings file" do
    inject(build_bmad_session(agent_type: "claude_code"))

    excluded = vscode_settings["files.exclude"]
    assert_equal BmadMethodInjector::BMAD_HIDDEN_PATHS.sort, excluded.keys.sort
    assert excluded.values.all?
    assert_includes excluded.keys, "skills-lock.json"
  end

  test "merges BMAD's exclusions into the settings already there" do
    @runtime.fs[BmadMethodInjector::VSCODE_SETTINGS_PATH] =
      JSON.generate("editor.fontSize" => 14, "files.exclude" => { "node_modules" => true })

    inject(build_bmad_session(agent_type: "claude_code"))

    settings = vscode_settings
    assert_equal 14, settings["editor.fontSize"]
    assert settings.dig("files.exclude", "node_modules")
    assert settings.dig("files.exclude", "_bmad")
  end

  test "replaces a settings file that is not JSON" do
    @runtime.fs[BmadMethodInjector::VSCODE_SETTINGS_PATH] = "{ invalid json }}}"

    inject(build_bmad_session(agent_type: "claude_code"))

    assert_equal BmadMethodInjector::BMAD_HIDDEN_PATHS.size, vscode_settings["files.exclude"].size
  end

  private

  def build_bmad_session(agent_type:, bmad_modules: nil, session_type: "auth_setup")
    config = { "bmad_enabled" => true }
    config["bmad_modules"] = bmad_modules if bmad_modules
    create(:terminal_session, user: @user, project: @project, agent_type: agent_type, session_type: session_type,
                              session_config: config)
  end

  def inject(session)
    BmadMethodInjector.new("cid-1", session, runtime: @runtime).inject!
  end

  def install_script_for(session)
    inject(session)
    @runtime.execs.select { |cmd| cmd[0] == "sh" && cmd[2].to_s.include?("bmad-method@") }.last&.dig(2)
  end

  def vscode_settings
    JSON.parse(@runtime.fs[BmadMethodInjector::VSCODE_SETTINGS_PATH])
  end
end
