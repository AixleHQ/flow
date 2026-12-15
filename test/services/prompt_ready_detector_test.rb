# frozen_string_literal: true

require "test_helper"

class PromptReadyDetectorTest < ActiveSupport::TestCase
  # `tmux capture-pane -p -e` of interactive sessions on the pinned CLIs: Claude Code
  # 2.1.334, Codex 0.173.0, Gemini CLI 0.60.0 and Grok Build 1.0.98.
  #   fresh_80x24          — the CLI as it starts, before any turn
  #   fresh_drafted_80x24  — the same, with "half typed note" typed into the box
  #   turn_ended_80x24     — after a turn ("Reply exactly PONG.")
  #   turn_ended_30x20     — the same on a narrow pane
  #   drafted_80x24        — after a turn, with "half typed note" in the box
  #   drafted_30x20        — the same on a narrow pane
  #   working_80x24        — while a turn writes a long list
  def styled(runtime, name) = file_fixture("terminal_panes/#{runtime}/#{name}.ansi").read

  def plain(runtime, name) = file_fixture("terminal_panes/#{runtime}/#{name}.txt").read

  STYLED = %w[claude_code codex gemini_cli grok].freeze

  STYLED.product(%w[fresh_80x24 turn_ended_80x24 turn_ended_30x20]).each do |runtime, capture|
    test "#{runtime} at rest with an empty box (#{capture}) takes a prompt" do
      assert PromptReadyDetector.ready?(styled(runtime, capture), agent_type: runtime)
    end
  end

  STYLED.product(%w[fresh_drafted_80x24 drafted_80x24 drafted_30x20]).each do |runtime, capture|
    test "#{runtime} with a draft in its box (#{capture}) does not" do
      refute PromptReadyDetector.ready?(styled(runtime, capture), agent_type: runtime)
    end
  end

  %w[claude_code gemini_cli grok].each do |runtime|
    test "#{runtime} in the middle of a turn does not take a prompt" do
      refute PromptReadyDetector.ready?(styled(runtime, "working_80x24"), agent_type: runtime)
    end
  end

  test "a narrow pane does not hide Grok's turn" do
    refute PromptReadyDetector.ready?(styled("grok", "working_40x20"), agent_type: "grok")
  end

  test "Claude Code's placeholder is dim, and the same words typed in are a draft" do
    fresh = styled("claude_code", "fresh_80x24")
    typed = fresh.gsub("\e[2m", "")

    assert PromptReadyDetector.ready?(fresh, agent_type: "claude_code")
    refute PromptReadyDetector.ready?(typed, agent_type: "claude_code")
  end

  test "a colour whose parameters hold a 2 is not read as dim" do
    fresh = styled("codex", "fresh_80x24")
    truecolor = fresh.sub("\e[2mAsk Codex to do anything", "\e[38;2;175;175;175mAsk Codex to do anything")

    refute PromptReadyDetector.ready?(truecolor, agent_type: "codex")
  end

  test "Codex running a tool shows that it works above an empty box" do
    working = styled("codex", "turn_ended_80x24")
              .sub(/^.*Worked for .*$/, "\e[2m• \e[0mWorking (17s • esc to interrupt) · 1 background terminal running")

    refute PromptReadyDetector.ready?(working, agent_type: "codex")
  end

  test "a draft typed while Codex worked stays in its box after the turn" do
    refute PromptReadyDetector.ready?(styled("codex", "drafted_while_working_80x24"), agent_type: "codex")
  end

  test "the runtimes TurnEndDetector measured rest at the prompt that ends their turn" do
    assert PromptReadyDetector.ready?(plain("kiro_cli", "turn_ended_80x24"), agent_type: "kiro_cli")
    assert PromptReadyDetector.ready?(plain("copilot_cli", "turn_ended_80x24"), agent_type: "copilot_cli")
    assert PromptReadyDetector.ready?(plain("antigravity_cli", "turn_ended"), agent_type: "antigravity_cli")
    assert PromptReadyDetector.ready?(plain("cursor_cli", "turn_ended"), agent_type: "cursor_cli")
    %w[turn_ended_80x24 turn_ended_40x24 error_turn_ended_80x24 error_turn_ended_40x24].each do |capture|
      assert PromptReadyDetector.ready?(plain("opencode", capture), agent_type: "opencode"), capture
    end
  end

  test "and not while they work or hold a draft" do
    refute PromptReadyDetector.ready?(plain("kiro_cli", "working"), agent_type: "kiro_cli")
    refute PromptReadyDetector.ready?(plain("copilot_cli", "working_80x24"), agent_type: "copilot_cli")
    refute PromptReadyDetector.ready?(plain("copilot_cli", "drafted_80x24"), agent_type: "copilot_cli")
    refute PromptReadyDetector.ready?(plain("antigravity_cli", "working"), agent_type: "antigravity_cli")
    refute PromptReadyDetector.ready?(plain("cursor_cli", "working"), agent_type: "cursor_cli")
    %w[working_80x24 working_40x24 drafted_80x24 drafted_40x24].each do |capture|
      refute PromptReadyDetector.ready?(plain("opencode", capture), agent_type: "opencode"), capture
    end
  end

  test "Kiro launching, then queueing what is typed while it connects its servers, then up" do
    assert_equal :launching, PromptReadyDetector.startup(plain("kiro_cli", "launching"), agent_type: "kiro_cli")
    assert_equal :queueing, PromptReadyDetector.startup(plain("kiro_cli", "initializing_80x24"), agent_type: "kiro_cli")
    assert_nil PromptReadyDetector.startup(plain("kiro_cli", "turn_ended_80x24"), agent_type: "kiro_cli")
    assert_nil PromptReadyDetector.startup(styled("kiro_cli", "fresh_80x24"), agent_type: "kiro_cli")
    assert_nil PromptReadyDetector.startup(plain("kiro_cli", "working"), agent_type: "kiro_cli")
    assert_nil PromptReadyDetector.startup(plain("kiro_cli", "launching"), agent_type: "claude_code")
  end

  test "the CLIs TurnEndDetector measured take a prompt as they start, before any turn" do
    assert PromptReadyDetector.ready?(styled("kiro_cli", "fresh_80x24"), agent_type: "kiro_cli")
    assert PromptReadyDetector.ready?(styled("cursor_cli", "fresh_80x24"), agent_type: "cursor_cli")
    assert PromptReadyDetector.ready?(styled("antigravity_cli", "fresh_80x24"), agent_type: "antigravity_cli")
    assert PromptReadyDetector.ready?(plain("opencode", "fresh_80x24"), agent_type: "opencode")
    assert PromptReadyDetector.ready?(plain("opencode", "fresh_40x24"), agent_type: "opencode")
  end

  test "a narrow Copilot pane cuts its hint line the same with a draft, so the box itself decides" do
    assert PromptReadyDetector.ready?(plain("copilot_cli", "turn_ended_30x20"), agent_type: "copilot_cli")
    refute PromptReadyDetector.ready?(styled("copilot_cli", "drafted_30x20"), agent_type: "copilot_cli")
  end

  test "a narrow Cursor pane wraps its status line under the box" do
    assert PromptReadyDetector.ready?(styled("cursor_cli", "turn_ended_30x20"), agent_type: "cursor_cli")
  end

  test "rows a narrow Gemini footer left behind after the pane grew do not hide its empty box" do
    assert PromptReadyDetector.ready?(styled("gemini_cli", "turn_ended_after_resize_80x24"), agent_type: "gemini_cli")
  end

  test "a Kiro session before its first turn takes a prompt, unlike TurnEndDetector's turn end" do
    started = plain("kiro_cli", "turn_ended").lines.reject { |line| line.include?("▸ Credits:") }.join

    assert PromptReadyDetector.ready?(started, agent_type: "kiro_cli")
    refute TurnEndDetector.idle?(started, agent_type: "kiro_cli")
  end

  test "an empty box quoted in the scrollback does not count once the agent has moved on" do
    moved_on = "#{styled('claude_code', 'turn_ended_80x24')}#{styled('claude_code', 'working_80x24')}"

    refute PromptReadyDetector.ready?(moved_on, agent_type: "claude_code")
  end

  test "an unread screen, or a runtime without a signature, is never at rest" do
    refute PromptReadyDetector.ready?(nil, agent_type: "claude_code")
    refute PromptReadyDetector.ready?("", agent_type: "claude_code")
    refute PromptReadyDetector.ready?(styled("claude_code", "turn_ended_80x24"), agent_type: "unmeasured_cli")
    refute PromptReadyDetector.measured?("unmeasured_cli")
    assert PromptReadyDetector.measured?("claude_code")
  end

  # Sessions::Chat::Bridge's pane: the conversation, then its input line.
  test "the chat bridge rests at an empty input line, and not during a turn or with a draft" do
    kind = Sessions::Chat::Bridge::SCREEN
    above = "\e[1m› Fix the build\e[0m\n  Fixed.\n"

    assert PromptReadyDetector.ready?("#{above}› \n\n", agent_type: kind)
    refute PromptReadyDetector.ready?("#{above}⋯ working · Esc to stop › ", agent_type: kind)
    refute PromptReadyDetector.ready?("#{above}› rename it", agent_type: kind)
    refute PromptReadyDetector.ready?("#{above}… starting ", agent_type: kind)
  end
end
