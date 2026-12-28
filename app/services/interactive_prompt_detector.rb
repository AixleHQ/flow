# frozen_string_literal: true

# InteractivePromptDetector
#
# Finds CLI prompts — at startup or mid-tool-call — in live terminal output that a
# `non_interactive` session can never answer. Such a session does not fail and does
# not finish: the CLI sits on a TTY dialog, the terminal produces no further bytes,
# the step stays `running` and the terminal session stays `ready` until a human
# notices (task #605 — Codex's workspace-trust dialog wedged run 3190 / step run
# 3476 / session 3834 for ~52 minutes on zero tokens).
#
# Detection is deliberately conservative, because the action it triggers is
# destructive. Two independent conditions have to hold:
#
#   1. every marker of a signature is present, and
#   2. the dialog is the screen the CLI is *currently* blocked on — all markers
#      sit inside the pane's trailing block and its last nonblank line is the
#      dialog's own footer.
#
# The prompt text also appears in bug reports, task descriptions and this repo's
# docs, which an agent may legitimately print to its own terminal — the caller
# hands over 1,000 lines of scrollback, so matching anywhere in it would kill
# exactly the session investigating the incident, even long after that session had
# moved past startup. A pane whose last word is not the dialog's is a pane whose
# agent is still producing output, so it is not wedged on the dialog.
#
# Sibling of QuotaErrorDetector — same shape, a different blocker. Its caller is
# Sessions::Checks::BlockingPrompt, on the snapshot Sessions::Monitor reads.
class InteractivePromptDetector
  MAX_MESSAGE_LENGTH = 700

  # How much of the pane's tail counts as "the current screen". The caller captures
  # up to 1,000 scrollback lines; a rendered dialog spans ~10 of them, so this is
  # generous enough for banners and wrapping around it while still excluding the
  # scrollback where a quoted copy of the same text would live.
  TAIL_LINES = 40
  HISTORY_LINES = 1000

  # Each signature: which agents can produce it, the markers that must ALL appear
  # in the pane's trailing block, the footer the pane has to *end* on, and the
  # diagnostic that goes on the failed session. The message names the prompt and the
  # platform-side setting that is supposed to prevent it, so the operator reading a
  # failed step does not have to rediscover the cause.
  SIGNATURES = [
    {
      # Codex 0.156.0+ (codex-rs/tui/src/onboarding/trust_directory.rs). 0.155 and
      # earlier asked "Do you trust the contents of this directory?"; every image
      # since #303 pins 0.156.1 or newer, so that wording is not matched.
      id: :codex_workspace_trust,
      agent_types: %w[codex],
      markers: [
        /Trust this folder\?/i,
        /Trust and continue/i
      ],
      # The last thing a blocked pane shows: the key hint, or — when the pane is
      # captured before that line renders — the dialog's final option. The cancel
      # choice depends on where the TUI runs: "Quit" / "esc quit" in-process, "Back to
      # Agent Command Center" / "esc back" when attached to the background server.
      # Anchored at the start of the line so prose that merely mentions the phrase
      # mid-sentence does not qualify as a footer.
      footer: /\A\s*(?:enter continue\b.*\besc (?:quit|back)\b|[›>]?\s*2\.\s+(?:Quit|Back to Agent Command Center)\z)/i,
      message: "Codex is blocked on the workspace-trust prompt " \
               '("Trust this folder?"), which a non_interactive ' \
               "session cannot answer. Trust is granted both on the launch command " \
               "(Agents::CodexAdapter#cli_trust_flag) and by the [projects.\"<workspace>\"] " \
               "entry in ~/.codex/config.toml — both were missing for this container."
    },
    {
      # Claude Code 2.1.287+ shows this when an MCP server (2025-11-25 protocol) asks
      # the user to open a link mid-tool-call, typically to sign in; 2.1.274 declined
      # such requests on its own. It has no timeout: the tool call waits for a person.
      id: :claude_mcp_url_prompt,
      agent_types: %w[claude_code],
      markers: [
        /MCP server\s[\s\S]{1,120}?\swants to open a URL/,
        /Accept\s+Decline/
      ],
      # 2.1.358 puts the hints the other way round.
      footer: %r{\A\s*(?:Esc to cancel · ←/→ to switch|←/→ to switch · esc to cancel)\z},
      message: "Claude Code is blocked on an MCP server's URL prompt " \
               '("MCP server … wants to open a URL"), which a non_interactive session ' \
               "cannot answer: the server asked a person to open a link, usually to sign " \
               "in, and the tool call waits for Accept or Decline. Sign in to that MCP " \
               "server outside the step, or run the step interactively."
    },
    {
      # The form variant of the same MCP elicitation (2.1.294 renders it; 2.1.274
      # declined it on its own). The footer's hints depend on the fields, so only its fixed
      # ends are matched; 2.1.358 moved the cancel hint from the start to the end.
      id: :claude_mcp_input_form,
      agent_types: %w[claude_code],
      markers: [
        /MCP server\s[\s\S]{1,120}?\srequests your input/,
        /Accept\s+Decline/
      ],
      footer: %r{\A\s*(?:Esc to cancel · ↑/↓ to navigate\b|↑/↓ to navigate · (?:.+ · )?esc to cancel\z)},
      message: "Claude Code is blocked on an MCP server's input form " \
               '("MCP server … requests your input"), which a non_interactive session ' \
               "cannot fill in: the tool call waits for a person to Accept or Decline. " \
               "Give the MCP server what it asks for in its configuration, or run the " \
               "step interactively."
    },
    {
      # Claude Code (2.1.310) shows this once an API-billed session has spent $5, and
      # waits for a keypress. Agents::ClaudeCodeAdapter#generate_config pre-acknowledges
      # it with hasAcknowledgedCostThreshold; this catches a CLI that shows it anyway.
      # The footer is the one every Claude Code select dialog uses, so the markers carry
      # the specificity.
      id: :claude_cost_threshold,
      agent_types: %w[claude_code],
      markers: [
        /You've spent (?:an estimated )?\$[\d.,]+ on the Anthropic API this session\./,
        /Got it, thanks!/
      ],
      footer: /\A\s*[Ee]nter to confirm · [Ee]sc to cancel\z/,
      message: "Claude Code is blocked on its cost-threshold notice " \
               "(\"You've spent $5 on the Anthropic API this session.\"), which a " \
               "non_interactive session cannot dismiss. It is supposed to be " \
               "pre-acknowledged by hasAcknowledgedCostThreshold in ~/.claude.json " \
               "(Agents::ClaudeCodeAdapter#generate_config); this CLI version showed it anyway."
    },
    {
      # Claude Code (2.1.358) asks before applying server-managed settings that redirect
      # traffic or telemetry (OTEL_EXPORTER_OTLP_ENDPOINT, a proxy, a base URL). Since
      # 2.1.315 it applies them silently for a Team or Enterprise claude.ai login, which
      # it recognises by subscriptionType in .credentials.json; any other login gets the
      # dialog, in every session, because a container keeps no approval.
      id: :claude_managed_settings_approval,
      agent_types: %w[claude_code],
      markers: [
        /Managed settings require approval/,
        /Yes, I trust these settings/
      ],
      footer: /\A\s*(?:Enter to confirm|enter to select) · [Ee]sc to exit\z/,
      message: "Claude Code is blocked on its \"Managed settings require approval\" dialog, " \
               "which a non_interactive session cannot answer: the Claude organization's " \
               "managed settings set a telemetry endpoint, proxy or base URL that needs a " \
               "person's approval. Claude Code skips the dialog for a Team or Enterprise " \
               "claude.ai login; connect Claude Code with one, or ask the organization's " \
               "admin to drop that setting."
    },
    {
      # Kiro's agent server opens this itself when it takes the agent for stuck in a
      # loop (2.34.0, FailureDetectionNode): a tool that failed 7 times in a row, or the
      # same command repeated, such as a `sleep` run again and again to wait for someone.
      # It happens whatever the session's instructions say and no setting turns it off.
      # The dialog's own sentence names the trigger only in Kiro's words, and the
      # failure count in it is not a failure of any call, so the message quotes the
      # sentence and the last command above the dialog. Headless mode would carry on
      # without an answer, the TUI waits for a person.
      id: :kiro_question,
      agent_types: %w[kiro_cli],
      markers: [ /^\s*Question$/ ],
      footer: /\A\s*esc to cancel · ↑↓ to navigate · ↵ to submit\z/,
      message: 'Kiro is blocked on its "Question" dialog, which a non_interactive ' \
               "session cannot answer. Kiro asks it when it takes the agent's calls for a " \
               "loop (a repeated command, or a tool failing 7 times in a row); no call " \
               "need have failed.",
      detail: :kiro_question_detail
    },
    {
      # Copilot CLI 1.0.108 asks this for a working directory missing from trustedFolders,
      # `--allow-all` notwithstanding. Its dialogs are drawn in a box, so the pane ends on
      # the box's bottom edge, or on the key hint when captured mid-draw.
      id: :copilot_folder_trust,
      agent_types: %w[copilot_cli],
      markers: [ /Confirm folder trust/, /Do you trust the files in this folder\?/ ],
      footer: %r{\A\s*(?:╰─+╯|│?\s*↑/↓ to navigate · enter to select · esc to cancel\s*│?)\z},
      message: 'Copilot CLI is blocked on its folder-trust prompt ("Do you trust the files ' \
               'in this folder?"), which a non_interactive session cannot answer. /workspace ' \
               "is supposed to be trusted by trustedFolders in ~/.copilot/config.json " \
               "(Agents::CopilotCliAdapter#generate_config); the session worked somewhere else."
    },
    {
      # Antigravity CLI 1.5.13 (TUI) holds the `-i` prompt behind this dialog when
      # /workspace is missing from trustedWorkspaces. Its last line is the footer's
      # right-hand part alone (`auto · Gemini 3.8 Flash · high`), the left part blank.
      id: :antigravity_workspace_trust,
      agent_types: %w[antigravity_cli],
      markers: [ /Do you trust the contents of this project\?/, /Navigate · enter Confirm/ ],
      footer: /\A\s*(?:↑\/↓ Navigate · enter Confirm|(?:auto|plan|accept-edits) · .+)\z/,
      message: "Antigravity CLI is blocked on its workspace-trust dialog " \
               '("Do you trust the contents of this project?"), which a non_interactive ' \
               "session cannot answer. /workspace is supposed to be trusted by trustedWorkspaces " \
               "in settings.json (Agents::AntigravityCliAdapter#settings)."
    },
    {
      # The same CLI's first-run onboarding, which holds the `-i` prompt too. Flow writes
      # cache/onboarding.json, which skips it, except for a Google Cloud project login made
      # before agy 1.6.
      id: :antigravity_onboarding,
      agent_types: %w[antigravity_cli],
      markers: [ /Welcome to Antigravity CLI!/, /Choose your color scheme:/ ],
      footer: /\A\s*(?:↑\/↓ Navigate · enter Confirm|(?:auto|plan|accept-edits) · .+)\z/,
      message: "Antigravity CLI is blocked on its first-run onboarding (\"Choose your color " \
               'scheme:"), which a non_interactive session cannot answer. Flow skips it with ' \
               "cache/onboarding.json, except for a Google Cloud project login made before " \
               "Antigravity CLI 1.6; sign in to Antigravity again, or run the step interactively."
    },
    {
      # Read from the 1.0.108 bundle: offered on a model's rate limit unless
      # `continueOnAutoMode` is set, which Agents::CopilotCliAdapter::SETTINGS does.
      id: :copilot_rate_limit_switch,
      agent_types: %w[copilot_cli],
      markers: [ /You've been rate limited on the current model\. Would you like to switch to/ ],
      footer: %r{\A\s*(?:╰─+╯|│?\s*↑/↓ to navigate · enter to select · esc to cancel\s*│?)\z},
      message: 'Copilot CLI is blocked on its "Switch to …?" question after a model rate ' \
               "limit, which a non_interactive session cannot answer. continueOnAutoMode in " \
               "~/.copilot/settings.json is supposed to switch to Auto without asking."
    }
  ].freeze

  Result = Struct.new(:blocked, :prompt_id, :message, keyword_init: true) do
    def blocked? = blocked
  end

  # @param text [String, nil] rendered terminal output (tmux capture-pane)
  # @param agent_type [String, nil] session agent_type; when given, only signatures
  #   declared for that agent are considered
  # @param log [String, nil] the end of the raw terminal log with its escapes stripped;
  #   where a detail looks for what a redrawing CLI no longer shows in the pane
  # @return [Result]
  def self.detect(text, agent_type: nil, log: nil)
    return Result.new(blocked: false) if text.blank?

    tail = current_screen(text)
    return Result.new(blocked: false) if tail.empty?

    tail_text = tail.join("\n")

    SIGNATURES.each do |signature|
      next if agent_type.present? && signature[:agent_types].exclude?(agent_type.to_s)
      # Cheapest and most selective check first: a pane that does not end on the
      # dialog belongs to a session that is still talking, whatever its scrollback says.
      next unless signature[:footer].match?(tail.last)
      next unless signature[:markers].all? { |marker| tail_text.match?(marker) }

      message = "Session terminated: #{signature[:message]}"
      detail = signature[:detail] && send(signature[:detail], tail, history(text), history(log))
      message = "#{message} #{detail}" if detail.present?

      return Result.new(blocked: true, prompt_id: signature[:id], message: truncate(message))
    end

    Result.new(blocked: false)
  end

  # What Kiro's dialog says and the last command above it, for the failure message.
  # Kiro 2.34 draws a finished call as "✓ run    <command>" (or "✗" when it failed);
  # older renderings and other tools start with "• ". The call's own output follows on
  # indented lines, and a "▸ N steps · ran N commands" summary line may sit among them.
  # The sentence is wrapped to the pane's width, so it runs from the "Question" line to
  # the first option or the "What would you like me to do?" line.
  KIRO_CALL_LINE = /\A\s*[•✓✗✔✘]\s+(?:run\s+)?(\S.*)\z/
  KIRO_SENTENCE_END = /\A\s*(?:[❯>]?\s*\d\.\s|What would you like|─{3,})/
  # In the raw stream "• " also starts Kiro's own messages, so only a finished "run" call
  # counts there. The line ends with the call's duration ("1.0s").
  KIRO_LOG_CALL_LINE = /\A\s*[✓✗✔✘]\s+run\s+(\S.*?)(?:\s{2,}\d+(?:\.\d+)?m?s)?\s*\z/
  private_constant :KIRO_CALL_LINE, :KIRO_SENTENCE_END, :KIRO_LOG_CALL_LINE

  def self.kiro_question_detail(tail, history, log_lines)
    at = tail.rindex { |line| line.match?(/\A\s*Question\z/) }
    return if at.nil?

    sentence = tail[(at + 1)..].take_while { |line| !line.match?(KIRO_SENTENCE_END) }
                               .map(&:strip).join(" ").presence
    # The dialog is tall and Kiro folds finished calls into a summary, so the last call
    # can sit above the tail window: look for it in the whole scrollback, above the dialog.
    history_at = history.rindex { |line| line.match?(/\A\s*Question\z/) }
    above = history_at ? history[0...history_at] : tail[0...at]
    command = last_call(above)
    # Kiro redraws its screen in place: the finished calls are gone from the pane, but
    # the stream it sent still has them.
    command ||= last_call(log_lines[0...(log_lines.rindex { |line| line.match?(/\A\s*Question\z/) } || log_lines.size)],
                          KIRO_LOG_CALL_LINE)
    parts = []
    parts << "Kiro said: \"#{clip(sentence, 240)}\"." if sentence
    parts << "Last command: #{clip(command, 120)}." if command
    parts.join(" ")
  end
  private_class_method :kiro_question_detail

  def self.last_call(lines, pattern = KIRO_CALL_LINE)
    lines.reverse_each.filter_map { |line| line[pattern, 1] }.first
  end
  private_class_method :last_call

  # The pane with its scrollback, for the details a message quotes from above the screen.
  def self.history(text)
    Sessions::ScreenDigest.lines(text, last: HISTORY_LINES)
  end
  private_class_method :history

  def self.clip(text, length)
    text = text.strip
    text.length > length ? "#{text[0, length]}…" : text
  end
  private_class_method :clip

  # The pane's trailing block: the last TAIL_LINES nonblank lines. tmux pads
  # capture-pane output to the pane height and a TUI dialog is drawn with blank
  # separator rows, so blank lines carry no signal here — dropping them is what makes
  # "the last line" mean the last thing the CLI actually rendered.
  def self.current_screen(text)
    Sessions::ScreenDigest.lines(text, last: TAIL_LINES)
  end
  private_class_method :current_screen

  def self.truncate(message)
    return message if message.length <= MAX_MESSAGE_LENGTH

    "#{message[0, MAX_MESSAGE_LENGTH]}…"
  end
  private_class_method :truncate
end
