# frozen_string_literal: true

# BmadMethodInjector
# Installs BMAD Method into an agent container: the skills the agent runtime reads,
# plus a configured `/workspace/_bmad/`.
#
# Called during session setup (before_exec) when bmad_enabled is true. A project
# pinned to BMAD v6 (`Project#bmad_version`) gets the 6.x install from
# BmadMethodInjector::Legacy instead.
class BmadMethodInjector
  # Verified against `bmad-method@7.2.1 --list-tools` (the installer's agents.json):
  # the tool id the installer takes and the folder its skills CLI writes for it.
  AGENT_TYPES = {
    "claude_code" => { tool: "claude-code", skills_dir: ".claude/skills" },
    "cursor_cli" => { tool: "cursor", skills_dir: ".agents/skills" },
    "codex" => { tool: "codex", skills_dir: ".agents/skills" },
    "gemini_cli" => { tool: "gemini-cli", skills_dir: ".agents/skills" },
    "antigravity_cli" => { tool: "antigravity-cli", skills_dir: ".agents/skills" },
    # The installer has a `grok` id (.grok/skills), but Grok CLI's `[compat.claude]`
    # scanning of `.claude/skills` is what Flow verified and relies on.
    "grok" => { tool: "claude-code", skills_dir: ".claude/skills" },
    "kiro_cli" => { tool: "kiro-cli", skills_dir: ".kiro/skills" },
    "copilot_cli" => { tool: "github-copilot", skills_dir: ".agents/skills" }
  }.freeze

  BMAD_HIDDEN_PATHS = %w[
    _bmad
    skills-lock.json
    .cursor/skills
    .claude/skills
    .agents/skills
    .gemini/skills
    .kiro/skills
  ].freeze

  WORKSPACE = "/workspace"
  VSCODE_SETTINGS_PATH = "/workspace/.vscode/settings.json"
  OUTPUT_FOLDER = "{project-root}/outputs"

  # Bumping this means re-verifying references/bmad-guide.md (BmadGuideTest).
  BMAD_METHOD_VERSION = "7.2.1"

  # Modules of the BMAD-METHOD repository, installed at the release tag. Without a
  # tag the installer takes each repository's main branch.
  RELEASE_MODULES = %w[core-tools method toolsmith creative founder].freeze
  # Modules kept in their own repositories, which follow their own tags.
  EXTERNAL_MODULES = %w[tea bmad-loop].freeze
  # v6 module codes a session config may still name. `wds` has no v7 release.
  MODULE_RENAMES = { "bmm" => "method", "cis" => "creative", "bmb" => "toolsmith", "loop" => "bmad-loop" }.freeze

  # The answers to the questions `setup.py --list-config-questions` asks for the
  # modules Flow installs by default. A question left unanswered stays pending
  # and changes nothing else.
  MODULE_ANSWERS = <<~TOML
    [modules."core-tools"]
    "design_system" = ""

    [modules."method"]
    "repo_topology" = "monorepo"
  TOML

  # A healthy install takes 15–25 s for core-tools and method. The ceiling has to
  # leave the rest of the exec phase room inside its own budget (AgentSessionStrategy).
  INSTALL_TIMEOUT = 180

  # How much of each captured stream survives into the recorded failure reason.
  # `bmad_install_error` is itself truncated to 500 chars when stored, so this
  # only has to keep the tail readable rather than bound the column.
  OUTPUT_EXCERPT_LIMIT = 800

  class InstallError < StandardError; end

  def self.modules_for(session)
    return Legacy.modules_for(session) if session.bmad_legacy?

    requested = session.bmad_modules.map { |code| MODULE_RENAMES.fetch(code, code) }
    ([ "core-tools" ] + requested).uniq & (RELEASE_MODULES + EXTERNAL_MODULES)
  end

  def self.skills_dir_for(agent_type)
    AGENT_TYPES.dig(agent_type, :skills_dir)
  end

  def initialize(container_id, session, runtime:)
    @container_id = container_id
    @session = session
    @runtime = runtime
  end

  # No Timeout.timeout around this: the install exec carries its own timeout, and
  # an asynchronous interrupt inside a Temporal activity can land anywhere,
  # including half way through a database write.
  def inject!
    run_bmad_install
    hide_bmad_in_vscode
    record_install_status("success")
  rescue Timeout::Error
    Rails.logger.warn("[BmadMethodInjector] Install timed out after #{INSTALL_TIMEOUT}s, proceeding without BMAD")
    record_install_status("failed", error: "Installation timed out after #{INSTALL_TIMEOUT}s")
  rescue StandardError => e
    # The activity was given up on, not the install: recording a failure would blame
    # BMAD, and proceeding keeps working on a container its workflow has abandoned.
    raise if Temporalio::Error.canceled?(e)

    Rails.logger.warn("[BmadMethodInjector] Install failed: #{e.message}, proceeding without BMAD")
    record_install_status("failed", error: e.message)
  end

  private

  attr_reader :container_id, :session, :runtime

  def run_bmad_install
    token_path = write_read_token
    cmd = build_install_command(token_path)
    result = runtime.exec(container_id, [ "sh", "-c", cmd ], timeout: INSTALL_TIMEOUT)
    exit_code = result[2].to_i

    if exit_code.zero?
      Rails.logger.info("[BmadMethodInjector] BMAD #{session.bmad_version} installed in container #{container_id}")
    else
      details = install_failure_details(result)
      Rails.logger.error("[BmadMethodInjector] Install failed (exit #{exit_code}): #{details}")
      raise InstallError, "BMAD install failed with exit code #{exit_code}: #{details}"
    end
  ensure
    runtime.exec(container_id, [ "sh", "-c", "rm -f #{Shellwords.escape(token_path)}" ]) if token_path
  end

  # The installer explains why it gave up on STDOUT — its prompt/logger writes
  # there — while STDERR carries npm's noise. Reporting stderr alone made every
  # real failure read as an unrelated `npm warn deprecated glob@…` line, which is
  # exactly how a GitHub rate-limit refusal stayed invisible in production: the
  # recorded reason named a deprecation warning and the actual 403 was dropped.
  # Both streams are kept, stdout first, with the token scrubbed out of each.
  def install_failure_details(result)
    streams = {
      "stdout" => redact_token(Array(result[0]).join).strip,
      "stderr" => redact_token(Array(result[1]).join).strip
    }

    excerpts = streams.filter_map do |name, text|
      "#{name}: #{text.last(OUTPUT_EXCERPT_LIMIT)}" if text.present?
    end

    excerpts.presence&.join(" | ") || "no output captured"
  end

  def hide_bmad_in_vscode
    existing_json = read_vscode_settings
    settings = parse_or_create_settings(existing_json)
    settings["files.exclude"] ||= {}
    BMAD_HIDDEN_PATHS.each { |path| settings["files.exclude"][path] = true }
    write_vscode_settings(JSON.pretty_generate(settings))
  end

  def build_install_command(token_path = nil)
    command = session.bmad_legacy? ? Legacy.new(session).install_command : install_script

    return command if token_path.blank?

    file = Shellwords.escape(token_path)
    "GITHUB_TOKEN=\"$(cat #{file})\"; rm -f #{file}; export GITHUB_TOKEN; #{command}"
  end

  # The installer only places the skills; `_bmad/` (config and the scripts every
  # skill runs through `uv`) comes from the `bmad` skill's setup, which asks its
  # questions in chat unless it is handed the answers. Without it the build and
  # review skills halt with "BMad is missing".
  def install_script
    skills = "#{WORKSPACE}/#{self.class.skills_dir_for(resolve_agent_type)}"
    answers = "/tmp/.aixle-bmad-answers-#{SecureRandom.hex(8)}.toml"
    setup = [
      "uv run --no-cache #{skills}/bmad/scripts/setup.py",
      "--project-root #{WORKSPACE}", "--skill #{skills}/bmad", "--root #{skills}",
      "--module-answers #{answers}"
    ].join(" ")

    [
      "set -e",
      installer_command,
      "printf '%s' #{shell_quote(MODULE_ANSWERS)} > #{answers}",
      "mkdir -p #{WORKSPACE}/_bmad/custom",
      "printf '%s' #{shell_quote(custom_config)} > #{WORKSPACE}/_bmad/custom/config.toml",
      setup,
      "rm -f #{answers}"
    ].join("\n")
  end

  def installer_command
    modules = self.class.modules_for(session).map do |code|
      RELEASE_MODULES.include?(code) ? "#{code}#v#{BMAD_METHOD_VERSION}" : code
    end

    [
      "npx -y bmad-method@#{BMAD_METHOD_VERSION} install",
      "--directory #{WORKSPACE}",
      "--modules #{modules.join(',')}",
      "--tools #{resolve_tool}",
      "--yes",
      "--no-telemetry"
    ].join(" ")
  end

  # `_bmad/custom/config.toml` is the team layer over the setup-owned
  # `_bmad/config.toml`; setup never rewrites it, and written before setup it keeps
  # setup from creating the default `_bmad-output/`. JSON string syntax is valid
  # TOML for a basic string.
  def custom_config
    lines = [ "[core]", "output_folder = #{OUTPUT_FOLDER.to_json}" ]
    lines << "project_name = #{session.project.name.to_json}" if session.project
    "#{lines.join("\n")}\n"
  end

  # The token reaches the installer through a 0600 file owned by the session's
  # user, read into the environment and deleted before anything runs — never in
  # the command, which is argv in the container and, on Kubernetes, part of the
  # exec request the apiserver logs.
  def write_read_token
    token = github_read_token
    return nil if token.blank?

    path = "/tmp/.aixle-gh-read-#{SecureRandom.hex(8)}"
    uid = AgentCredentialsService.for(session.agent_type).adapter.container_uid
    runtime.write_file(container_id, path, token, mode: 0o600, uid: uid, gid: uid)
    path
  end

  # Unauthenticated api.github.com allows 60 requests/hour PER SOURCE IP, and
  # every agent container in a cluster NATs through one address. The 6.x
  # installer resolves each external module's tag through that API, and the
  # skills CLI the 7.x installer wraps reads GITHUB_TOKEN too. This reuses the
  # scopeless public-read token the skills catalog already carries
  # (Settings.github.read_token). Absent, the install still runs on the anonymous
  # budget. It is scrubbed from everything this class logs or records.
  def github_read_token
    Settings.github.read_token.presence
  end

  def redact_token(text)
    token = github_read_token
    return text if token.blank?

    text.gsub(token, "[REDACTED]")
  end

  # POSIX single-quoting: everything is literal inside '…', and an embedded
  # quote closes, escapes, and reopens.
  #
  # The block form of gsub is required, not cosmetic: in a replacement STRING
  # `\'` is the post-match back-reference, so the escape would expand to the
  # rest of the value instead of a quote.
  def shell_quote(value)
    "'#{value.to_s.gsub("'") { "'\\''" }}'"
  end

  def resolve_agent_type
    raise ArgumentError, "Unknown agent_type for BMAD: #{session.agent_type}" unless AGENT_TYPES.key?(session.agent_type)

    session.agent_type
  end

  def resolve_tool
    AGENT_TYPES.dig(resolve_agent_type, :tool)
  end

  def read_vscode_settings
    result = runtime.exec(container_id, [ "cat", VSCODE_SETTINGS_PATH ])
    return nil unless result[2].to_i.zero?

    Array(result[0]).join.presence
  end

  def parse_or_create_settings(json_string)
    return {} if json_string.blank?

    JSON.parse(json_string)
  rescue JSON::ParserError => e
    Rails.logger.warn("[BmadMethodInjector] Malformed .vscode/settings.json, overwriting: #{e.message}")
    {}
  end

  def write_vscode_settings(json_content)
    runtime.write_file(container_id, VSCODE_SETTINGS_PATH, json_content)
  end

  def record_install_status(status, error: nil)
    session.merge_jsonb!(:context_metadata, { "bmad_install_status" => status,
                                              "bmad_version" => session.bmad_version,
                                              "bmad_install_error" => error&.to_s&.truncate(500) }.compact)
  rescue StandardError => e
    Rails.logger.warn("[BmadMethodInjector] Failed to record install status: #{e.message}")
  end
end
