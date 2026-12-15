# frozen_string_literal: true

require "test_helper"

class TurnEndDetectorTest < ActiveSupport::TestCase
  # `tmux capture-pane` of kiro-cli 3.0.0 (`--v3 chat`, TUI), task #208. In a 160x45 pane:
  #   turn_ended                — the agent replied and ended its turn without calling a tool
  #   turn_ended_provider_error — the turn ended on a failed model call (the proxy dropped it)
  #   turn_ended_after_nudge    — the agent answered Sessions::Checks::TurnEnd's message, then stopped again
  #   working                   — mid-turn, while a shell tool runs
  # The same turn end at other pane sizes, and on 2.34.0:
  #   turn_ended_80x24          — the hint line fits; the window a laptop web terminal leaves
  #   turn_ended_220x50         — a wide pane
  #   turn_ended_30x20          — a narrow pane: the placeholder, the hint and the Credits line wrap
  #   turn_ended_2_34_0_80x24   — kiro-cli 2.34.0 with `--v3`, at 80x24
  def pane(name) = file_fixture("terminal_panes/kiro_cli/#{name}.txt").read

  %w[turn_ended_80x24 turn_ended_220x50 turn_ended_30x20 turn_ended_2_34_0_80x24].each do |capture|
    test "a Kiro turn end captured as #{capture} is a turn end" do
      assert TurnEndDetector.idle?(pane(capture), agent_type: "kiro_cli")
    end
  end

  test "a draft in the wrapped prompt box of a narrow pane is not a turn end" do
    drafted = pane("turn_ended_30x20").sub(/›  ask a question or describe\n   a task ↵/, "›  please also check the\n   tests")

    refute_equal pane("turn_ended_30x20"), drafted
    refute TurnEndDetector.idle?(drafted, agent_type: "kiro_cli")
  end

  test "a Kiro turn that ended at the prompt is a turn end" do
    assert TurnEndDetector.idle?(pane("turn_ended"), agent_type: "kiro_cli")
  end

  test "a Kiro turn ended by a provider error is a turn end too" do
    assert TurnEndDetector.idle?(pane("turn_ended_provider_error"), agent_type: "kiro_cli")
  end

  test "the turn after a reminder ends on the same screen" do
    assert TurnEndDetector.idle?(pane("turn_ended_after_nudge"), agent_type: "kiro_cli")
  end

  test "a working Kiro is not at a turn end" do
    refute TurnEndDetector.idle?(pane("working"), agent_type: "kiro_cli")
  end

  test "a draft in the prompt box is a person typing, not a turn end" do
    drafted = pane("turn_ended").sub("ask a question or describe a task ↵", "please also check the")

    refute TurnEndDetector.idle?(drafted, agent_type: "kiro_cli")
  end

  test "the prompt before any turn has finished is not a turn end" do
    started = pane("turn_ended").lines.reject { |line| line.include?("▸ Credits:") }.join

    refute TurnEndDetector.idle?(started, agent_type: "kiro_cli")
  end

  test "a turn end quoted in the scrollback does not count once the agent has moved on" do
    moved_on = "#{pane('turn_ended')}#{pane('working')}"

    refute TurnEndDetector.idle?(moved_on, agent_type: "kiro_cli")
  end

  # `tmux capture-pane` of Copilot CLI 1.0.108 (TUI, `--no-ask-user -i`) after the agent
  # replied and ended its turn, at several pane sizes, plus:
  #   turn_ended_web_terminal_112x16 — a platform session whose pane the web terminal sized,
  #                                    where the prompt box is drawn as `╻▄▄▄` / `┃` / `╹▀▀▀`
  #   working_80x24                  — mid-turn, while a shell tool runs
  #   drafted_80x24                  — the turn has ended and a draft sits in the prompt box
  def copilot_pane(name) = file_fixture("terminal_panes/copilot_cli/#{name}.txt").read

  %w[turn_ended_80x24 turn_ended_40x20 turn_ended_30x20 turn_ended_220x50 turn_ended_web_terminal_112x16].each do |capture|
    test "a Copilot turn end captured as #{capture} is a turn end" do
      assert TurnEndDetector.idle?(copilot_pane(capture), agent_type: "copilot_cli")
    end
  end

  test "a working Copilot is not at a turn end" do
    refute TurnEndDetector.idle?(copilot_pane("working_80x24"), agent_type: "copilot_cli")
  end

  test "a draft in Copilot's prompt box is not a turn end" do
    refute TurnEndDetector.idle?(copilot_pane("drafted_80x24"), agent_type: "copilot_cli")
  end

  test "Copilot's prompt before any AI credits are spent is not a turn end" do
    started = copilot_pane("turn_ended_80x24").gsub(/Session: [\d.]+ AIC used/, "")

    refute TurnEndDetector.idle?(started, agent_type: "copilot_cli")
  end

  test "a Copilot turn end does not count once the agent has moved on" do
    moved_on = "#{copilot_pane('turn_ended_80x24')}#{copilot_pane('working_80x24')}"

    refute TurnEndDetector.idle?(moved_on, agent_type: "copilot_cli")
    refute TurnEndDetector.idle?(copilot_pane("turn_ended_80x24"), agent_type: "kiro_cli")
  end

  # `tmux capture-pane` of OpenCode 2.5.1 `opencode mini` at 80x24 and 40x24: before a turn,
  # mid-turn, after a turn, after a turn that ended on a provider error and with a draft.
  def opencode_pane(name) = file_fixture("terminal_panes/opencode/#{name}.txt").read

  %w[turn_ended_80x24 turn_ended_40x24 error_turn_ended_80x24 error_turn_ended_40x24].each do |capture|
    test "an OpenCode turn end captured as #{capture} is a turn end" do
      assert TurnEndDetector.idle?(opencode_pane(capture), agent_type: "opencode")
    end
  end

  %w[80x24 40x24].each do |size|
    test "OpenCode at #{size} is not at a turn end mid-turn, with a draft or before its first turn" do
      refute TurnEndDetector.idle?(opencode_pane("working_#{size}"), agent_type: "opencode")
      refute TurnEndDetector.idle?(opencode_pane("drafted_#{size}"), agent_type: "opencode")
      refute TurnEndDetector.idle?(opencode_pane("fresh_#{size}"), agent_type: "opencode")
    end
  end

  # Antigravity CLI 1.5.13 TUI, captured on staging (task #324): 120x40 unless named.
  def antigravity_pane(name) = file_fixture("terminal_panes/antigravity_cli/#{name}.txt").read

  test "an Antigravity turn that ended at the empty input box is a turn end" do
    assert TurnEndDetector.idle?(antigravity_pane("turn_ended"), agent_type: "antigravity_cli")
    assert TurnEndDetector.idle?(antigravity_pane("turn_ended_40x20"), agent_type: "antigravity_cli")
    assert TurnEndDetector.idle?(antigravity_pane("turn_ended_after_typing"), agent_type: "antigravity_cli")
  end

  # The reply is on screen before the turn ends; only the footer tells.
  test "a working Antigravity is not at a turn end" do
    refute TurnEndDetector.idle?(antigravity_pane("working"), agent_type: "antigravity_cli")
  end

  # agy resumes the turn by itself when the background command ends.
  test "an Antigravity turn waiting on a background command is not a turn end" do
    refute TurnEndDetector.idle?(antigravity_pane("background_task"), agent_type: "antigravity_cli")
  end

  test "a draft in Antigravity's input box is not a turn end" do
    draft = antigravity_pane("turn_ended_after_typing").sub(/^>$/, "> also check the README")

    refute TurnEndDetector.idle?(draft, agent_type: "antigravity_cli")
  end

  # Cursor CLI 2026.12.02-5c6ebdc TUI at 80x24: its chrome as an automatic session's
  # terminal log replays it in tmux, the agent's text above it made up.
  def cursor_pane(name) = file_fixture("terminal_panes/cursor_cli/#{name}.txt").read

  test "a Cursor turn that ended at its follow-up prompt is a turn end" do
    assert TurnEndDetector.idle?(cursor_pane("turn_ended"), agent_type: "cursor_cli")
  end

  test "a Cursor turn end with a plan in the chat is a turn end" do
    with_plan = cursor_pane("turn_ended").sub("→ Add a follow-up", "→ Add a follow-up — /plan to review and build")

    assert TurnEndDetector.idle?(with_plan, agent_type: "cursor_cli")
  end

  test "a working Cursor is not at a turn end" do
    refute TurnEndDetector.idle?(cursor_pane("working"), agent_type: "cursor_cli")
  end

  # The screen a Cursor session shows while its prompt waits for the Flow tools.
  test "Cursor's prompt before its first turn is not a turn end" do
    new_chat = cursor_pane("turn_ended").sub("→ Add a follow-up", "→ Plan, search, build anything")

    refute TurnEndDetector.idle?(new_chat, agent_type: "cursor_cli")
  end

  test "a draft in Cursor's prompt box is not a turn end" do
    draft = cursor_pane("turn_ended").sub("→ Add a follow-up", "→ also check the README")

    refute TurnEndDetector.idle?(draft, agent_type: "cursor_cli")
  end

  test "a Cursor turn end does not count once the agent has moved on" do
    moved_on = cursor_pane("turn_ended") + <<~PANE
      Aixle: your turn ended, but this automatic session is not finished.

        Continuing: the board tools answer now.

          aixle-tools board_add_comment

       ⠠⠛ Calling  12.1k tokens
    PANE

    refute TurnEndDetector.idle?(moved_on, agent_type: "cursor_cli")
  end

  test "runtimes without a measured signature are never at a turn end" do
    refute TurnEndDetector.idle?(pane("turn_ended"), agent_type: "claude_code")
    refute TurnEndDetector.idle?(pane("turn_ended"), agent_type: nil)
  end

  test "an empty pane is not a turn end" do
    refute TurnEndDetector.idle?("", agent_type: "kiro_cli")
    refute TurnEndDetector.idle?(nil, agent_type: "kiro_cli")
  end

  test "the chat bridge's turn has ended once its input line is back" do
    kind = Sessions::Chat::Bridge::SCREEN

    assert TurnEndDetector.idle?("› Fix the build\n  Fixed.\n› ", agent_type: kind)
    assert TurnEndDetector.idle?("› Fix the build\n  Fixed.\n› a draft", agent_type: kind)
    refute TurnEndDetector.idle?("› Fix the build\n  • Run `make`\n⋯ working · Esc to stop › ", agent_type: kind)
  end
end
