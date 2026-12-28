# frozen_string_literal: true

# QuotaErrorDetector
#
# Recognises an agent CLI that has stopped on its provider's quota or credit error.
#
# Two kinds of caller hand it text:
#
#   - .detect reads a session's stored error message. Every caller passes the
#     session's agent_type, so only its own provider counts.
#   - .detect_on_screen reads terminal output: a live pane (Sessions::Checks::QuotaError,
#     Sessions::LogTail) or a finished session's stored log (CompleteStepActivity,
#     Sessions::LogTail). That text is mostly the agent's own work, and an agent greps,
#     reads, edits and tests code that names these errors: this class, its tests, the
#     run failure reasons. Task #195: a Kiro session was failed within a minute of
#     grepping a line of ShowPage.tsx that held one of OpenAI's identifiers, and runs
#     that survived the scan were still failed at step completion by the same text in
#     their stored log. So terminal output is read only for the session's own
#     provider, and only on its trailing block, where a CLI renders the error it
#     stopped on. Whether a live pane has also gone quiet is the caller's to check
#     (QUIET_BEFORE_FAIL), because only the caller can read the pane's last output
#     time.
class QuotaErrorDetector
  MAX_MESSAGE_LENGTH = 500

  # How much of a live pane counts as "the current screen", as in
  # InteractivePromptDetector and Sessions::AuthPause: a CLI's error plus the prompt
  # box or status line drawn under it, never the 1,000 lines of scrollback.
  TAIL_LINES = 40

  # A CLI that stopped on a quota error prints nothing more, and a working agent
  # does. A live pane has to have been silent this long before its screen counts.
  QUIET_BEFORE_FAIL = 1.minute

  PATTERNS = {
    anthropic: [
      /credit balance(?:\s+is)?\s+too low/i,
      /insufficient_quota/i,
      /billing_hard_limit/i,
      /Add funds:.*platform\.claude\.com/i,
      /individual spend limit/i,
      /workspace API usage limits/i,
      /You will regain access on/i,
      # Claude Code 2.1.318's subscription stops, built as "You've hit your <window>"; the
      # model-scoped windows (Opus, Sonnet, Fable) are left out because the CLI can carry
      # on with another model after them.
      /You['’]ve hit your (?:5-hour|session|weekly|usage credit) limit/i
    ],
    gemini: [
      /Usage limit reached/i,
      /RESOURCE_EXHAUSTED/i,
      /Resource has been exhausted.*check quota/i,
      /Quota exceeded for metric:.*generativelanguage/i,
      /You exceeded your current quota.*generativelanguage/i,
      /\[API Error: got status: 429/i,
      /request a quota increase through AI Studio/i,
      # Antigravity CLI (Google AI credits), read from the 1.3.1 binary. Not caught by
      # anthropic's "credit balance" pattern: Google writes "credits balance".
      /AI credits balance is too low/i,
      /You have exhausted your quota on this model/i,
      # Gemini CLI 0.60 for an API key's daily quota, as its ACP error carries it.
      /You have exhausted your daily quota on this model/i,
      # Antigravity CLI for a Gemini Enterprise login whose prepaid wallet is empty: 1.5.17+,
      # and 1.6's "Your organization is out of prepaid AI credits".
      /prepaid balance is insufficient/i,
      /out of prepaid AI credits/i
    ],
    openai: [
      /You exceeded your current quota/i,
      /insufficient_credits/i,
      /quota_exceeded/i,
      /Quota exceeded. Check your plan and billing details/i,
      # Codex's ChatGPT-plan stop; the CLI prints a typographic apostrophe.
      /You['’]ve hit your usage limit/i,
      # Codex 0.172+ (openai/codex#62329) names the API spend limit that stopped it.
      /Your API (?:key|project|organization) has reached its spend limit/i,
      # Codex 0.180 (openai/codex#66999) for a gateway's own spend limit.
      /You['’]ve reached your spend limit/i,
      # Codex's TUI for a workspace owner whose workspace ran out.
      /You['’]ve reached your usage limit/i,
      /Your workspace is out of credits/i
    ],
    cursor: [
      /reached your normal usage limit/i,
      /you'?re out of usage/i,
      /increase your limit to continue/i,
      /usage limit has been reached/i
    ],
    # Grok CLI's own rendered limit messages, plus the phrases it classifies a
    # quota/billing rejection by ("out of credits", "usage balance exhausted").
    xai: [
      /out of credits/i,
      /usage balance exhausted/i,
      /Add credits and retry/i,
      /You['’]?ve hit the rate limit for your plan/i,
      /You hit your (?:weekly|free usage) limit/i,
      /Purchase credits to keep using Grok/i,
      /reached your free Grok Build usage limit/i,
      /You['’]?ve hit the credit limit for your plan/i,
      /You['’]?ve hit your spending cap/i
    ],
    # Kiro meters in credits, and its CLI exits 1 for every failure — a bad flag and an
    # exhausted plan are the same exit code — so the rendered message is the only thing
    # that tells a quota stop apart from a crash.
    kiro: [
      /reached your (?:hourly |daily |weekly |monthly )?usage limit/i,
      /reached your overage limit/i,
      # Kiro CLI 3.14 on an Amazon Q Developer Pro plan.
      /reached the monthly limit of [\d,]+ requests/i
    ],
    # Copilot CLI 1.0.108's own limit messages, read from its bundle. A model's rate limit
    # is not here: `continueOnAutoMode` (Agents::CopilotCliAdapter::SETTINGS) switches the
    # session to Auto and carries on.
    github_copilot: [
      /You'?ve hit your (?:session )?rate limit\./i,
      /You'?ve reached your weekly rate limit/i,
      /AI[- ]credit limit reached/i,
      /Increase or remove the session limit to continue/i
    ]
  }.then do |patterns|
    # OpenCode prints a provider's error in the provider's own words, next to its own limit
    # messages (2.5.1, core/src/session/to-session-error.ts) and xAI's team spending limit,
    # which it passes on as the bare code.
    patterns.merge(
      opencode: [
        /ChatGPT usage limit reached/i,
        /reached the usage limit your ChatGPT workspace admin set/i,
        /OpenCode Go (?:\S+ )?usage limit reached/i,
        /Workspace usage limit reached\. Model use is paused/i,
        /reached the spend limit for this model/i,
        /Free usage limit reached\. Connect a provider/i,
        /personal-team-blocked:spending-limit/i
      ] + patterns.values_at(:anthropic, :openai, :gemini, :xai).flatten
    )
  end.freeze

  # The provider whose errors each agent CLI renders (AgentCredentialsService::ADAPTERS).
  # Antigravity runs on Google's models and Google's credits.
  AGENT_PROVIDERS = {
    "claude_code" => :anthropic,
    "codex" => :openai,
    "gemini_cli" => :gemini,
    "antigravity_cli" => :gemini,
    "cursor_cli" => :cursor,
    "grok" => :xai,
    "kiro_cli" => :kiro,
    "copilot_cli" => :github_copilot,
    "opencode" => :opencode
  }.freeze

  Result = Struct.new(:quota_error, :provider, :message, keyword_init: true) do
    def quota_error? = quota_error
  end

  # @param text [String, nil]
  # @param agent_type [String, nil] the session's agent_type. When it names a known
  #   agent, only that agent's provider is matched; without one every provider is.
  # @return [Result]
  def self.detect(text, agent_type: nil)
    return Result.new(quota_error: false) if text.blank?

    patterns_for(agent_type).each do |provider, patterns|
      next unless patterns.any? { |pat| text.match?(pat) }

      return Result.new(
        quota_error: true,
        provider: provider,
        message: extract_message(text, patterns)
      )
    end

    Result.new(quota_error: false)
  end

  # Terminal output, live or stored: matched on its trailing TAIL_LINES nonblank lines
  # only, with the session's own provider's patterns.
  #
  # @param text [String, nil] terminal output: a tmux capture-pane, or an ANSI-stripped log
  # @param agent_type [String, nil] the session's agent_type
  # @return [Result]
  def self.detect_on_screen(text, agent_type:)
    detect(current_screen(text), agent_type: agent_type)
  end

  def self.patterns_for(agent_type)
    provider = AGENT_PROVIDERS[agent_type.to_s]
    provider ? PATTERNS.slice(provider) : PATTERNS
  end

  # tmux pads capture-pane output to the pane height, so blank lines carry no signal:
  # dropping them is what makes the tail the last thing the CLI actually rendered.
  def self.current_screen(text)
    Sessions::ScreenDigest.lines(text, last: TAIL_LINES).join("\n")
  end

  def self.extract_message(text, patterns)
    lines = text.to_s.lines.map(&:strip).reject(&:empty?)
    matching_line = lines.find { |line| patterns.any? { |pat| line.match?(pat) } }
    return truncate(matching_line) if matching_line

    patterns.each do |pat|
      match = text.match(pat)
      return truncate(match[0]) if match
    end

    truncate(text)
  end

  def self.truncate(message)
    return message if message.length <= MAX_MESSAGE_LENGTH

    "#{message[0, MAX_MESSAGE_LENGTH]}…"
  end
  private_class_method :patterns_for, :current_screen, :truncate
end
