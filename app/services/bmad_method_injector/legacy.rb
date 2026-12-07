# frozen_string_literal: true

class BmadMethodInjector
  # The BMAD 6.x install, kept for projects whose workflows were written against
  # 6.x skill names and its epics.md / sprint-status.yaml layout
  # (`Project#bmad_version`). Delete with that column once those projects end.
  class Legacy
    VERSION = "6.11.0"

    AGENT_TYPE_TO_TOOL = {
      "cursor_cli" => "cursor",
      "claude_code" => "claude-code",
      "codex" => "codex",
      "gemini_cli" => "gemini",
      "antigravity_cli" => "gemini",
      "grok" => "claude-code",
      "kiro_cli" => "kiro",
      "copilot_cli" => "github-copilot"
    }.freeze

    # Since 6.10.0 every module but `bmm` is cloned from GitHub, one
    # api.github.com tag lookup each, so `bmb` and `cis` are left out by default.
    DEFAULT_MODULES = %w[bmm wds].freeze

    LANGUAGE_CODE_TO_NAME = {
      "en" => "English",
      "ru" => "Russian",
      "es" => "Spanish",
      "zh" => "Chinese",
      "fr" => "French",
      "de" => "German",
      "ja" => "Japanese",
      "pt" => "Portuguese",
      "it" => "Italian",
      "pl" => "Polish",
      "uk" => "Ukrainian"
    }.freeze

    DEFAULT_LANGUAGE = "English"

    def self.modules_for(session)
      session.bmad_modules
    end

    def initialize(session)
      @session = session
    end

    def install_command
      parts = [ "npx -y bmad-method@#{VERSION} install" ]
      parts << "--directory /workspace"
      parts << "--tools #{tool}"
      modules = self.class.modules_for(session).join(",")
      parts << "--modules #{modules}" if modules.present?
      parts << "--user-name #{sanitize_cli_arg(user_name)}"
      parts << "--communication-language #{sanitize_cli_arg(language)}"
      parts << "--document-output-language English"
      parts << "--output-folder outputs"
      parts << "--yes"
      parts.join(" ")
    end

    private

    attr_reader :session

    def tool
      AGENT_TYPE_TO_TOOL.fetch(session.agent_type) do
        raise ArgumentError, "Unknown agent_type for BMAD: #{session.agent_type}"
      end
    end

    # npx re-parses arguments and drops shell quoting,
    # so spaces in values break Commander.js option parsing.
    def sanitize_cli_arg(value)
      value.to_s.gsub(/\s+/, "_")
    end

    def language
      code = SessionCompany.membership_for(session)&.preferred_agent_language
      LANGUAGE_CODE_TO_NAME.fetch(code, DEFAULT_LANGUAGE)
    end

    def user_name
      session.user&.name.presence || session.user&.email || "Developer"
    end
  end
end
