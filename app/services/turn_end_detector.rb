# frozen_string_literal: true

# TurnEndDetector
#
# Recognises a CLI that finished its turn and is waiting at its own input prompt for
# the next message. In a `non_interactive` session nobody will type that message: the
# session ends only through `finish_session`, so an agent that ends its turn without
# calling it leaves the step `running` until something notices (task #208 — run
# 51997 / session 55530 sat like this for ~80 minutes; session 47395 waited out the
# 30-minute no-output watchdog after a provider error ended its turn).
#
# Unlike InteractivePromptDetector this is not a blocker: its caller,
# Sessions::Checks::TurnEnd, types a reminder into the pane rather than failing the
# session. Same shape as InteractivePromptDetector, and the same rule that only the
# current screen counts, never the scrollback.
#
# Only runtimes measured in their TUI have a signature. A runtime without one is still
# ended by Sessions::Checks::NoOutput once its screen stops changing.
class TurnEndDetector
  # The pane's trailing block, as in InteractivePromptDetector: blank rows carry no
  # signal, and a TUI's idle screen is a handful of chrome lines under the last turn.
  TAIL_LINES = 40

  # OpenCode mini's status line when no turn runs; shared with PromptReadyDetector.
  OPENCODE_STATUS_AT_REST = /\A(?!.*\besc (?:interrupt|stop)\b).+ · /

  SIGNATURES = {
    # Kiro CLI 3.14.0, 3.0.0 and 2.34.0 (`--v3`, TUI). A finished turn prints its summary,
    # `turn 0.24 credits · session …` (`▸ Credits: turn …` before 3.10.3), then the prompt box
    # comes back with its placeholder.
    # While a turn runs, the same line reads `Kiro is working · 6s`; with a draft typed
    # into it, it shows the draft. Below the prompt sits a right-aligned hint line
    # (`/sessions to resume · /copy to clipboard`).
    #
    # Measured on 3.0.0 at 30x20, 40x20, 80x24, 160x45 and 220x50, and on 2.34.0 at 80x24.
    # The TUI redraws for the pane's width, and tmux sizes the window to the client that was
    # active last (`window-size latest`) and keeps that size after it detaches, so a web
    # terminal on a narrow screen leaves a narrow pane behind. From 80 columns down to 40 the placeholder stays on
    # one line and only the hint wraps, to two lines. At 30 the placeholder itself wraps
    # after `describe`, which leaves three lines under the prompt's first line. So the
    # prompt is matched on its start, `› ask a question`, which a draft replaces.
    #
    # A turn that ended on a provider error (task #208, case 2) leaves the same screen,
    # with the error line above the summary.
    #
    # Kiro starts a turn by itself when a command it left running in the background ends, so
    # while `⊙ 1 tool running · ctrl+g to view` shows under the summary no turn has ended
    # (3.14.0). Agents::KiroCliAdapter::CLI_SETTINGS stops Kiro from moving commands there.
    "kiro_cli" => {
      prompt: /\A\s*›\s+ask a question\b/,
      # Lines the CLI draws under the prompt's first line: the rest of a wrapped
      # placeholder and the hint, which wraps too on a narrow pane.
      lines_below_prompt: 3,
      # The turn summary, above the status chrome between it and the prompt: separators,
      # the trust and root notices (up to four lines when the root warning is not
      # shortened), and the model line, each of which wraps on a narrow pane.
      above: { match: /\A\s*(?:▸ Credits: turn [\d.,]+ • session|turn [\d.,]+ credits ·)/, within: 12 },
      busy_above: { match: /\A\s*⊙ \d+ .*\brunning\b/, within: 12 }
    },
    # Copilot CLI 1.0.108 (TUI). The pane ends on a hint line under the prompt box. A
    # finished turn leaves `← open sidebar · Interactive · …`, cut down to `Interactive`
    # and the model on a narrow pane; while a turn runs the same line reads `● Working ·
    # … ctrl+c interrupt`, and with a draft in the box it lists `@ files/sessions`. The
    # session's `Session: 2.38 AIC used` line sits four lines above the hint, whether the
    # box is drawn with rules (`❯` between two `───` lines) or, in the platform's web
    # terminal, as `╻▄▄▄` / `┃` / `╹▀▀▀`.
    #
    # Measured at 30x20, 40x20, 80x24, 112x16 and 220x50. On a plan still billed in premium
    # requests the CLI shows no usage figure, so no turn end is seen and
    # Sessions::Checks::NoOutput ends the session instead.
    "copilot_cli" => {
      prompt: /\A\s*(?:← open sidebar · Interactive · |Interactive\s{2,})/,
      lines_below_prompt: 0,
      above: { match: /Session: [\d.,]+ AIC used\z/, within: 6 }
    },
    # Antigravity CLI 1.5.13 (TUI, `-i`). The pane ends on a footer that starts with
    # `? for shortcuts` at rest and `esc to cancel` while a turn runs, at every width (the
    # model part on its right is dropped below about 60 columns). Above it sit a rule, the
    # input box line and another rule; the box line is the `> Auto mode: …` placeholder, or
    # a bare `>` once anything has been typed into it. A turn that left a command running in
    # the background puts a task panel between the box and the footer and is resumed by agy
    # itself when the command ends, so an input box anywhere but two lines up is no turn
    # end. agy prints no per-turn summary; the screen before the `-i` prompt is submitted
    # looks the same, but lasts under a second, and Sessions::Checks::TurnEnd waits for a
    # second pass on the same screen.
    "antigravity_cli" => {
      prompt: /\A\s*\? for shortcuts\b/,
      lines_below_prompt: 0,
      above: { match: /\A>(?:\z| Auto mode: )/, at: 2 }
    },
    # Cursor CLI 2026.12.02-5c6ebdc (TUI). Once the chat has a turn in it, the empty prompt
    # box reads `→ Add a follow-up` (before the first turn, `→ Plan, search, build
    # anything`), and while a turn runs the same line ends in `ctrl+c to stop`. Under it sit
    # the status line (`Auto Balance · 27.4% · 1 file edited … Run Everything`) and the
    # working directory. The placeholder alone says a turn has ended, so nothing above it is
    # matched. A turn waiting on a tool keeps its spinner turning, so it never shows the
    # same screen to Sessions::Checks::TurnEnd's second pass.
    #
    # Measured at 80x24, on automatic sessions' terminal logs replayed into tmux; the
    # placeholders and the `ctrl+c to stop` condition are the CLI's own code.
    "cursor_cli" => {
      prompt: /\A\s*→ Add a follow-up(?!.*ctrl\+c to stop)/,
      # The status line, which a narrow pane may wrap, and the working directory.
      lines_below_prompt: 3
    },
    # OpenCode 2.5.1, `opencode mini`. The pane ends on a status line, `Build · <model> ·
    # <tokens> · <provider> · ctrl+p menu` at rest, cut from the right on a narrow pane; while
    # a turn runs it starts with a spinner and `esc interrupt` (`esc stop` at 40 columns).
    # Above it sits the one-line input box, a bare `┃` when empty, and above that a finished
    # turn's summary, `Build · qwen-small · 34.1s`; a turn that ended on a provider error
    # prints the error above the same summary. Before the first turn the box holds a grey
    # placeholder and there is no summary.
    #
    # Measured at 80x24 and 40x24: before a turn, mid-turn, after a turn, after an error turn
    # and with a draft.
    # Sessions::Chat::Bridge: the input line is back at `›` once a turn has ended.
    Sessions::Chat::Bridge::SCREEN => { prompt: /\A›(?:\s|\z)/, lines_below_prompt: 0 },
    "opencode" => {
      prompt: OPENCODE_STATUS_AT_REST,
      lines_below_prompt: 0,
      above: [
        { match: /\A\s*┃\z/, at: 1 },
        { match: / · \d+(?:\.\d+)?(?:ms|s|m|h)(?: \d+(?:\.\d+)?(?:ms|s|m))*\s*\z/, at: 2 }
      ]
    }
  }.freeze

  # Claude Code 2.1.334, Codex 0.173.0, Gemini CLI 0.60.0 and Grok Build 1.0.98, measured in
  # automatic sessions at 30x20, 40x20, 80x24 and 160x45. Their turn end is their input box
  # at rest and empty, as PromptReadyDetector reads it on the styled screen: Claude Code and
  # Codex draw the placeholder of an empty box dim, and only the attribute tells it from a
  # draft. The box looks the same before the first turn, but an automatic session's prompt
  # is the CLI's argument, and its turn starts with the CLI.
  #
  # No summary marks every turn end: Codex's `Worked for 6s • 14:41` and Claude Code's
  # `✻ Baked for 4s` are missing after a turn that a provider error ended, and Gemini and Grok
  # keep their spinner above the box for the whole turn. What each needs besides the box:
  AT_REST_SIGNATURES = {
    # Claude Code starts a turn by itself when a shell it left running in the background
    # ends ("Background command … completed"), so while one runs no turn has ended. The
    # turn's summary above the box says so (`· 1 shell still running`, wrapped onto a second
    # line on a narrow pane), and so does the mode line under it (`· 1 shell · ↓ to manage`,
    # cut to `bypass permissions on ·` at 30 columns).
    "claude_code" => {
      busy_above: { match: /still running/, within: 3 },
      busy_below: /↓ to manage|\b\d+ shells?\b|·\z/
    },
    # Codex shows nothing while it streams its answer, so the box at rest needs the mark of a
    # finished turn above it: `Worked for 6s • 14:41`, or the `■` line of a turn that an
    # error or an interrupt ended, which may wrap.
    "codex" => { above: { match: /\A\s*(?:Worked for \d|■ )/, within: 8 } },
    "gemini_cli" => {},
    "grok" => {}
  }.freeze

  # @param text [String, nil] rendered terminal output (tmux capture-pane)
  # @param agent_type [String, nil] the session's runtime
  # @param styled [String, nil] the visible pane with its SGR escapes (capture-pane -e), which
  #   the runtimes in AT_REST_SIGNATURES are read from
  # @return [Boolean] whether the pane ends on the runtime's idle prompt after a turn
  def self.idle?(text, agent_type:, styled: nil)
    if (at_rest = AT_REST_SIGNATURES[agent_type.to_s])
      return at_rest?(styled, agent_type.to_s, at_rest)
    end

    signature = SIGNATURES[agent_type.to_s]
    return false if signature.nil? || text.blank?

    screen = current_screen(text)
    prompt_at = screen.rindex { |line| line.match?(signature[:prompt]) }
    return false if prompt_at.nil? || prompt_at < screen.length - 1 - signature[:lines_below_prompt]
    return false if busy_above?(screen, prompt_at, signature)

    Array.wrap(signature[:above]).all? do |above|
      lines_above(screen, prompt_at, above).any? { |line| line.match?(above[:match]) }
    end
  end

  def self.at_rest?(styled, agent_type, signature)
    return false unless PromptReadyDetector.ready?(styled, agent_type: agent_type)

    screen = current_screen(styled.gsub(PromptReadyDetector::ESCAPE, ""))
    prompt = PromptReadyDetector::SIGNATURES.fetch(agent_type)[:prompt]
    prompt_at = screen.rindex { |line| line.match?(prompt) }
    return false if prompt_at.nil?
    return false if signature[:busy_below] && screen[(prompt_at + 1)..].any? { |line| line.match?(signature[:busy_below]) }

    return false if busy_above?(screen, prompt_at, signature)

    Array.wrap(signature[:above]).all? do |above|
      lines_above(screen, prompt_at, above).any? { |line| line.match?(above[:match]) }
    end
  end
  private_class_method :at_rest?

  def self.busy_above?(screen, prompt_at, signature)
    busy = signature[:busy_above]
    busy.present? && lines_above(screen, prompt_at, busy).any? { |line| line.match?(busy[:match]) }
  end
  private_class_method :busy_above?

  # What has to show above the prompt for the screen to be a finished turn: a line
  # `within` that many lines of it (a turn summary), or the line exactly `at` that many
  # lines up (an input box that is empty). A signature may list several, all of which must show.
  def self.lines_above(screen, prompt_at, above)
    return screen[[ prompt_at - above[:within], 0 ].max...prompt_at] if above[:within]

    at = prompt_at - above.fetch(:at)
    at >= 0 ? [ screen[at] ] : []
  end
  private_class_method :lines_above

  def self.current_screen(text)
    Sessions::ScreenDigest.lines(text, last: TAIL_LINES)
  end
  private_class_method :current_screen
end
