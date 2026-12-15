# frozen_string_literal: true

# PromptReadyDetector
#
# Recognises a CLI resting at its own input prompt with nothing in its input box, so that
# text typed into the pane now becomes a turn of its own. Pages::Delivery types its prompt
# only then. Typed at any other moment the text goes wrong, as measured on every runtime:
#
#   - while a turn runs, Codex and Kiro take it as steering and drop the work the turn was
#     doing (the other CLIs queue it);
#   - a draft a person left in the input box goes out joined to it, on every CLI
#     ("half typed noteNew review feedback on the page: …");
#   - a dialog drawn in place of the input box (a permission question, a menu) takes it
#     as its answer.
#
# It reads the screen with its attributes (Sessions::Snapshot's `styled_screen`): Claude
# Code and Codex draw the placeholder of an empty box as dim text, and only the attribute
# tells it from a draft. Every other signature is matched on the plain text. As in
# TurnEndDetector, only the current screen counts, never the scrollback.
#
# A screen can look at rest for a moment while a turn runs: Codex streams its answer with
# no working line on screen. Pages::Delivery therefore also wants the same screen on two
# reads (a running turn redraws it), which this detector leaves to it.
#
# A runtime without a signature is not judged here (.measured?).
class PromptReadyDetector
  SGR = /\e\[([\d;]*)m/
  ESCAPE = /\e\[[\d;?]*[A-Za-z]/

  # Per runtime, on the plain text of the screen's last TurnEndDetector::TAIL_LINES lines:
  #
  #   prompt       the input box's line; the last match on the screen is the box
  #   lines_below  how many lines the CLI draws under it, at most, at any pane width
  #   empty        :dim when what follows `prompt` on that line has to be drawn dim (a
  #                placeholder) or be absent; nil when `prompt` matches an empty box only
  #   busy         a line that, from `busy_within` lines above the box down, says a turn runs
  #   above        a line that has to sit exactly `at` lines above the box
  SIGNATURES = {
    # Claude Code 2.1.334. The box sits between two rules: `❯` and a no-break space, then
    # the dim placeholder (`Try "edit <filepath> to…"`) before the first turn, nothing
    # after one, or the draft in plain text. The person's own earlier prompts in the
    # transcript start `❯` with an ordinary space. Under the box: the rule and the mode
    # line, which ends in `esc to interrupt` while a turn runs. Measured at 30x20, 40x20
    # and 80x24.
    "claude_code" => {
      prompt: /\A❯ /, lines_below: 3, empty: :dim,
      busy: /esc to interrupt/, busy_within: 0
    },
    # Codex 0.173.0. `› ` and the dim placeholder (`Ask Codex to do anything`), or the
    # draft in plain text; the person's earlier prompts start `› ` too, higher up. Under
    # the box: the model line and the hint line (`← for agents · ? for shortcuts`), each
    # cut to one line on a narrow pane. A turn that runs a tool shows `• Working (17s • esc
    # to interrupt)` above the box; while it streams its answer nothing says so, which is
    # what the second read is for. Measured at 40x20 and 80x24.
    "codex" => {
      prompt: /\A› /, lines_below: 3, empty: :dim,
      busy: /esc to interrupt/, busy_within: 3
    },
    # Gemini CLI 0.60.0. The box is drawn with `▄`/`▀` rows; its line is ` * ` (YOLO mode;
    # ` > ` otherwise) and the placeholder `Type your message or @path/to/file`, which a
    # draft replaces and a narrow pane wraps after `or`. The person's earlier prompts sit in
    # the same kind of box higher up. Under it: the bottom row and the two-line footer, which
    # a narrow pane wraps to three, and after the pane grows again the rows the narrow
    # footer left behind, until Gemini next redraws. A running turn shows its spinner line
    # above the box, ending `(esc to cancel, 8s)`. Measured at 30x20, 40x20 and 80x24.
    "gemini_cli" => {
      prompt: /\A [*>!] +Type your message or\b/, lines_below: 8,
      busy: /\(esc to cancel, /, busy_within: 6
    },
    # Grok Build 1.0.98. A bare `❯` with no placeholder, then the status line (cut with `…`
    # on a narrow pane); a draft follows the `❯`. A running turn puts a spinner line right
    # above it (`⠙ Thinking… 10s`, `⠹ Responding…`). Measured at 30x20, 40x20 and 80x24.
    "grok" => {
      prompt: /\A❯\z/, lines_below: 2,
      busy: /\A[\u2800-\u28ff] /, busy_within: 1
    },
    # Kiro CLI 3.8.1, measured as TurnEndDetector's signature: the placeholder `› ask a
    # question` is the empty box, `Kiro is working · 6s` replaces it while a turn runs, and
    # a draft replaces it too.
    "kiro_cli" => {
      prompt: /\A\s*›\s+ask a question\b/, lines_below: 3
    },
    # Copilot CLI 1.0.119. TurnEndDetector's hint line, `← open sidebar · Interactive · …`
    # with nothing in the box and no turn running; on a narrow pane it is cut to
    # `Interactive` and the model whether or not a draft is in the box, so the box itself,
    # two lines up, has to be empty too: a bare `❯` between rules, or `┃` in the web
    # terminal's drawing. Measured at 30x20, 40x20 and 80x24.
    "copilot_cli" => {
      prompt: /\A\s*(?:← open sidebar · Interactive · |Interactive\s{2,})/, lines_below: 0,
      above: { match: /\A[❯┃]\z/, at: 2 }
    },
    # Antigravity CLI 1.5.22, as TurnEndDetector's: the footer starts `? for shortcuts` at
    # rest, and the box two lines up is the placeholder or a bare `>`; a draft follows the `>`.
    "antigravity_cli" => {
      prompt: /\A\s*\? for shortcuts\b/, lines_below: 0,
      above: { match: /\A>(?:\z| Auto mode: )/, at: 2 }
    },
    # Cursor CLI 2026.12.02-5c6ebdc, as TurnEndDetector's, with the placeholder of a chat
    # that has had no turn yet (`→ Plan, search, build anything`) counted too. A 30-column
    # pane wraps the status line under the box to three lines. Measured at 30x20, 40x20
    # and 80x24.
    "cursor_cli" => {
      prompt: /\A\s*→ (?:Add a follow-up|Plan, search, build anything)(?!.*ctrl\+c to stop)/, lines_below: 4
    },
    # OpenCode 2.5.1 `opencode mini`, as TurnEndDetector's: the status line at rest, and the
    # box above it empty, or showing the grey placeholder (`Ask anything, / for commands, @ for
    # context…`, wrapped on a narrow pane) before the first turn. The placeholder is coloured,
    # not dim, so its last line is matched by its text.
    "opencode" => {
      prompt: TurnEndDetector::OPENCODE_STATUS_AT_REST, lines_below: 0,
      above: { match: /\A\s*┃(?: .*context…)?\s*\z/, at: 1 }
    },
    # Sessions::Chat::Bridge (TerminalSession#screen_kind): its input line at rest is `›`
    # with nothing typed after it; during a turn it reads `⋯ working`.
    Sessions::Chat::Bridge::SCREEN => { prompt: /\A›\z/, lines_below: 0 }
  }.freeze

  # Kiro CLI V3 before its first prompt: `⠋ Launching...` alone on the screen while it
  # starts, then `Initializing · type to queue a message` in place of the box while it
  # connects its MCP servers, redrawing the screen as it goes. What is typed then waits
  # in its queue for the first turn. The launch line stays on the screen above the
  # banner once Kiro is up.

  STARTUP = {
    "kiro_cli" => { launching: /\A[\u2800-\u28ff] Launching\.\.\./, queueing: /\bInitializing · type to queue a message\b/ }
  }.freeze

  def self.measured?(agent_type) = SIGNATURES.key?(agent_type.to_s)

  # :launching or :queueing while the CLI starts (STARTUP), nil once it is up or when the
  # runtime has no startup signature.
  def self.startup(styled, agent_type:)
    signature = STARTUP[agent_type.to_s]
    return if signature.nil? || styled.blank?

    plain = screen(styled).last
    return :launching if plain.last.to_s.match?(signature[:launching])

    queue = plain.rindex { |line| line.match?(signature[:queueing]) }
    prompt = SIGNATURES.fetch(agent_type.to_s)[:prompt]
    :queueing if queue && plain[queue..].none? { |line| line.match?(prompt) }
  end

  # @param styled [String, nil] the visible pane with its SGR escapes (tmux capture-pane -e)
  # @param agent_type [String, nil] the session's runtime
  # @return [Boolean] whether the CLI rests at an empty input prompt
  def self.ready?(styled, agent_type:)
    signature = SIGNATURES[agent_type.to_s]
    return false if signature.nil? || styled.blank?

    rows, plain = screen(styled)
    at = plain.rindex { |line| line.match?(signature[:prompt]) }
    return false if at.nil? || at < plain.length - 1 - signature[:lines_below]
    return false if busy?(plain, at, signature)
    return false if signature[:above] && !plain[at - signature[:above][:at]].to_s.match?(signature[:above][:match])

    signature[:empty] != :dim || undimmed(rows[at]).sub(signature[:prompt], "").strip.empty?
  end

  # The screen's last lines that show something, styled and plain. A row of escapes alone
  # (a colour carried over from the row above) is as blank as an empty one.
  def self.screen(styled)
    pairs = styled.to_s.dup.force_encoding(Encoding::UTF_8).scrub.lines.filter_map do |row|
      plain = row.gsub(ESCAPE, "").rstrip
      [ row.chomp, plain ] unless plain.empty?
    end
    pairs.last(TurnEndDetector::TAIL_LINES).transpose.then { |both| both.empty? ? [ [], [] ] : both }
  end
  private_class_method :screen

  def self.busy?(plain, at, signature)
    return false unless signature[:busy]

    plain[[ at - signature[:busy_within], 0 ].max..].any? { |line| line.match?(signature[:busy]) }
  end
  private_class_method :busy?

  # The text of a line that is not drawn dim (SGR 2, until 22 or a reset).
  def self.undimmed(line)
    dim = false
    line.split(/(#{ESCAPE})/o).each_with_object(+"") do |part, text|
      if (codes = part[SGR, 1])
        dim = dim_after(codes, dim)
      elsif !part.match?(ESCAPE)
        text << part unless dim
      end
    end
  end
  private_class_method :undimmed

  # A colour's own parameters (`38;5;n`, `38;2;r;g;b`) are skipped, so that a 2 among them
  # is not read as dim.
  def self.dim_after(codes, dim)
    params = codes.empty? ? [ 0 ] : codes.split(";").map(&:to_i)
    index = 0
    while index < params.length
      case params[index]
      when 0, 22 then dim = false
      when 2 then dim = true
      when 38, 48, 58 then index += params[index + 1] == 5 ? 2 : 4
      end
      index += 1
    end
    dim
  end
  private_class_method :dim_after
end
