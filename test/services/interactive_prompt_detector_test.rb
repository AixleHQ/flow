# frozen_string_literal: true

require "test_helper"

class InteractivePromptDetectorTest < ActiveSupport::TestCase
  # `tmux capture-pane` of Copilot CLI 1.0.108 in a 100x30 pane, started in a directory
  # missing from trustedFolders. `--allow-all` does not answer this dialog.
  COPILOT_TRUST_PANE = <<~PANE
    ╭──────────────────────────────────────────────────────────────────────────────────────────────────╮
    │ Confirm folder trust                                                                             │
    │ ──────────────────────────────────────────────────────────────────────────────────────────────── │
    │ ╭──────────────────────────────────────────────────────────────────────────────────────────────╮ │
    │ │ /workspace                                                                                   │ │
    │ ╰──────────────────────────────────────────────────────────────────────────────────────────────╯ │
    │                                                                                                  │
    │ Copilot can read files in this folder and, with your permission, edit them or run code and shell │
    │ commands. It will remember your permissions for the rest of this session.                        │
    │                                                                                                  │
    │ Do you trust the files in this folder?                                                           │
    │                                                                                                  │
    │ ❯ 1. Yes                                                                                         │
    │   2. Yes, and remember this folder for future sessions                                           │
    │   3. No (Esc)                                                                                    │
    │                                                                                                  │
    │ ↑/↓ to navigate · enter to select · esc to cancel                                                │
    ╰──────────────────────────────────────────────────────────────────────────────────────────────────╯
  PANE

  # `tmux capture-pane` of Codex 0.161.0 parked on its folder-trust dialog in an
  # 80x24 pane (tmux's detached default), the TUI running in-process. `--yolo` does
  # not cover this dialog, and a non_interactive session has nobody to press Enter.
  CODEX_TRUST_PANE = <<~PANE

      Folder access
      /workspace

      Trust this folder? Codex can read, edit, and run files here, subject to your
      permission settings. Folder settings can run code automatically, even
      without a model request. Continue only if you trust these files. Your trust
      decision will be saved.

    › 1. Trust and continue
      2. Quit

      enter continue · esc quit
  PANE

  # The same CLI's idle chat screen, which is what a Codex pane ends on whenever the
  # session got past startup.
  CODEX_CHAT_SCREEN = <<~PANE

      >_ OpenAI Codex (v0.161.0)
         /workspace

    › Ask Codex to do anything

      ? for shortcuts
  PANE

  # `tmux capture-pane` of Claude Code 2.1.294 in a 120x30 pane while an MCP server on the
  # 2025-11-25 protocol answers a tool call with a URL-mode elicitation and never reports
  # completion. Still on screen after 2.5 minutes: there is no timeout.
  CLAUDE_MCP_URL_PANE = <<~PANE
     ▐▛███▛█   Claude Code v2.1.294
    ▝▜██████▀  Opus 5.5 · API Usage Billing
     ▝▝   ▝▝   /workspace
    ❯ Call the login tool, then say done.
    ● Calling urlmock · 22s…
    #{"─" * 120}
      MCP server “urlmock” wants to open a URL
      Sign in to Example to let the agent read your issues.
      https://auth.example.com/oauth/authorize?client_id=urlmock&state=abc123
      ❯ Accept    Decline
      Esc to cancel · ←/→ to switch
  PANE

  # The same CLI and server when the elicitation is a form instead of a URL.
  CLAUDE_MCP_FORM_PANE = <<~PANE
     ▐▛███▛█   Claude Code v2.1.294
    ▝▜██████▀  Opus 5.5 · API Usage Billing
     ▝▝   ▝▝   /workspace
    ❯ Call the login tool, then say done.
    ● Calling urlmock · 22s…
    #{"─" * 120}
      MCP server “urlmock” requests your input
      Which Example project should the agent use?
      ❯ * Project: Type something…
        Accept    Decline
      Esc to cancel · ↑/↓ to navigate · Backspace to unset
  PANE

  # Claude Code's idle screen after the turn ended.
  CLAUDE_CHAT_SCREEN = <<~PANE
    ● done
    ✻ Worked for 0s · done 2:11 PM
    #{"─" * 120}
    ❯
    #{"─" * 120}
      ⏵⏵ bypass permissions on (shift+tab to cycle) · ← for agents
  PANE

  # `tmux capture-pane` of Claude Code 2.1.310 in a 120x30 pane, API-key billed, once the
  # session's cost crossed $5 and with hasAcknowledgedCostThreshold absent from
  # ~/.claude.json. The notice waits for a keypress.
  CLAUDE_COST_THRESHOLD_PANE = <<~PANE
     ▐▛███▛█   Claude Code v2.1.310
    ▝▜██████▀  Sonnet 4.5 · API Usage Billing
     ▝▝   ▝▝   /workspace
    ❯ Say done.
    ● done
    ✻ Sautéed for 0s · done 3:13 PM
    #{"─" * 120}
      You've spent $5 on the Anthropic API this session.

      Learn more about how to monitor your spending:
      https://code.claude.com/docs/en/costs

      ❯ 1. Got it, thanks!

      Enter to confirm · Esc to cancel
  PANE

  # Claude Code 2.1.334 at startup, rebuilt from a stored session log (80 columns), when the
  # organization's server-managed settings set OTEL_EXPORTER_OTLP_ENDPOINT and the login
  # carried no subscriptionType. The step sat on it until the 30-minute watchdog.
  CLAUDE_MANAGED_SETTINGS_PANE = <<~PANE
    #{"─" * 80}
     Managed settings require approval

     Your organization has configured Claude Code to send telemetry to the
     destination below. Depending on your organization's settings, this can include
     the content of your prompts and responses.

     Telemetry destination:
       · OTEL_EXPORTER_OTLP_ENDPOINT=https://telemetry.example.com/api/otel

     Only accept if you recognize this as your organization's telemetry collector.

     Approving applies: env var ×1 — this redirects where telemetry from this
     machine is sent.

     ❯ 1. Yes, I trust these settings
       2. No, exit Claude Code

     Enter to confirm · Esc to exit
  PANE

  # `tmux capture-pane` of the same Claude Code dialogs on 2.1.358, in an 80x24 pane: the
  # footers are lowercase, and the cancel hint comes last.
  CLAUDE_2_1_358_PANES = {
    claude_mcp_url_prompt: [ <<~PANE ],
      ❯ Sign me in.
        Calling elicit… (ctrl+o to expand)
      #{"─" * 80}
        MCP server “elicit” wants to open a URL

        Sign in to continue
        https://example.com/login?x=1

        ❯ Accept    Decline

        ←/→ to switch · esc to cancel
    PANE
    claude_mcp_input_form: [ <<~TEXT_FIELD, <<~CHECKBOX ],
      ❯ Ask me.
      ● Calling elicit… (ctrl+o to expand)
      #{"─" * 80}
        MCP server “elicit” requests your input

        What is your name?

        ❯ Name*:  Type something…

          Accept    Decline

        ↑/↓ to navigate · backspace to unset · esc to cancel
    TEXT_FIELD
      ❯ Ask me.
      ● Calling elicit… (ctrl+o to expand)
      #{"─" * 80}
        MCP server “elicit” requests your input

        What is your name?

        ❯ OK:    not set
          Env:   not set

          Accept    Decline

        ↑/↓ to navigate · backspace to unset · space to toggle · esc to cancel
    CHECKBOX
    claude_cost_threshold: [ <<~PANE ],
      ● All done here.
      ✻ Brewed for 0s · done 11:42 AM
      #{"─" * 80}
        You've spent an estimated $5 on the Anthropic API this session.

        Learn more about how to monitor your spending:
        https://code.claude.com/docs/en/costs

        ❯ 1. Got it, thanks!

        enter to confirm · esc to cancel
    PANE
    claude_managed_settings_approval: [ <<~PANE ]
      #{"─" * 80}
       Managed settings require approval

       Your organization has configured Claude Code to send telemetry to the
       destination below. Depending on your organization's settings, this can include
       the content of your prompts and responses.

       Telemetry destination:
         · OTEL_EXPORTER_OTLP_ENDPOINT=https://otel.example.com

       Only accept if you recognize this as your organization's telemetry collector.

       Approving applies: env var ×1 — this redirects where telemetry from this
       machine is sent.

       ❯ No, exit Claude Code
         Yes, I trust these settings

       enter to select · esc to exit
    PANE
  }.freeze

  # `tmux capture-pane` of Kiro CLI 2.34.0 (`--v3`, TUI) in a 160x45 pane after an MCP
  # tool failed 7 times in a row. The session's steering said nobody can answer; the
  # dialog was still on screen 4 minutes later.
  KIRO_QUESTION_PANE = <<~PANE
    • flaky_check
        ╰ attempt=7
        MCP tool error: ERROR: upstream timeout (503)

    #{"─" * 160}
     Trust All Tools active, confirmations are off · /quit to exit
    #{"─" * 160}
     Question
     I've been trying to use "tool_call(aixle-tools::flaky_check)" but it's failed 7 times in a row. I'm clearly stuck in a loop.

     What would you like me to do?

     ❯ 1. Cancel
       2. Keep Iterating
       Type a different answer…
    #{"─" * 160}
       esc to cancel · ↑↓ to navigate · ↵ to submit
  PANE

  # The same session once someone chose Keep Iterating: the agent is working again.
  KIRO_WORKING_SCREEN = <<~PANE
      › Keep Iterating
    • flaky_check
        ╰ attempt=8
        MCP tool error: ERROR: upstream timeout (503)
    ᗥ Thinking... (esc to cancel)
    #{"─" * 160}
     Trust All Tools active, confirmations are off · /quit to exit
    #{"─" * 160}
    Default · auto · ◔ 3%                                                                                                                                 /workspace

    ›  Kiro is working · 30s · Type to steer · Ctrl+S to queue
  PANE

  test "detects the Codex workspace-trust prompt and names it in the message" do
    result = InteractivePromptDetector.detect(CODEX_TRUST_PANE, agent_type: "codex")

    assert result.blocked?
    assert_equal :codex_workspace_trust, result.prompt_id
    assert_match(/workspace-trust prompt/, result.message)
    assert_match(/Trust this folder\?/, result.message)
    assert_match(/non_interactive/, result.message)
    assert_operator result.message.length, :<=, InteractivePromptDetector::MAX_MESSAGE_LENGTH
  end

  # Attached to Codex's background server the dialog offers to go back to the agent
  # list instead of quitting.
  test "detects the prompt when the TUI runs on the background server" do
    daemon_pane = CODEX_TRUST_PANE.sub("2. Quit", "2. Back to Agent Command Center").sub("esc quit", "esc back")

    result = InteractivePromptDetector.detect(daemon_pane, agent_type: "codex")

    assert result.blocked?
  end

  # A narrow pane wraps the disclosure differently and the dialog drops its blank
  # rows (codex-rs/tui/src/onboarding/snapshots/…__long_checkout_40x13.snap).
  test "detects the prompt wrapped to a narrow pane" do
    narrow = <<~PANE
        Folder access
        /workspace
        Trust this folder? Codex can read,
        edit, and run files here, subject to
        your permission settings. Folder
        settings can run code automatically,
        even without a model request.
        Continue only if you trust these
        files. Your trust decision will be
        saved.
      › 1. Trust and continue
        2. Quit
        enter continue · esc quit
    PANE

    result = InteractivePromptDetector.detect(narrow, agent_type: "codex")

    assert result.blocked?
  end

  test "detects the prompt when the agent_type is unknown to the caller" do
    result = InteractivePromptDetector.detect(CODEX_TRUST_PANE)

    assert result.blocked?
  end

  test "ignores a signature another agent produced" do
    result = InteractivePromptDetector.detect(CODEX_TRUST_PANE, agent_type: "claude_code")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  # The single most dangerous false positive: the phrase travels through bug
  # reports, task descriptions and this very repo's docs, so an agent that prints
  # the incident it is investigating must not be killed for quoting it.
  test "does not fire on the prompt text quoted without the dialog around it" do
    quoted = <<~TEXT
      Reading task 605: Codex asks "Trust this folder?" and waits on "Trust and continue",
      which a non_interactive step cannot press. Investigating the launch path.
    TEXT

    result = InteractivePromptDetector.detect(quoted, agent_type: "codex")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  # The dangerous shape the phrase-only test above does not cover: the *complete*
  # dialog, printed verbatim by a session that then keeps working. The pane no longer
  # ends on the dialog but on Codex's own composer, so the session is not on it.
  test "does not fire on the complete dialog quoted before ordinary agent output" do
    investigating = <<~TEXT
      #{CODEX_TRUST_PANE}
      That is the wedge from task 605. Reading app/services/agents/codex_adapter.rb
      to check how the launch command grants trust.
      #{CODEX_CHAT_SCREEN}
    TEXT

    result = InteractivePromptDetector.detect(investigating, agent_type: "codex")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  # capture-pane hands over 1,000 lines of scrollback. A dialog that scrolled out of
  # sight long ago must not be read as the screen the CLI is blocked on now.
  test "does not fire on a dialog left far behind in the scrollback" do
    scrolled_away = CODEX_TRUST_PANE + Array.new(60) { |i| "  ✓ test case #{i} passed" }.join("\n")

    result = InteractivePromptDetector.detect(scrolled_away, agent_type: "codex")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  # tmux pads capture-pane output to the pane height, so the real wedged pane arrives
  # with trailing blank rows after the dialog — they are padding, not output.
  test "detects the prompt through the blank rows tmux pads the pane with" do
    result = InteractivePromptDetector.detect("#{CODEX_TRUST_PANE}\n\n\n\n", agent_type: "codex")

    assert result.blocked?
  end

  # The pane can be captured in the instant before the key hint renders, leaving the
  # last option as the final line.
  test "detects the prompt when the pane ends on the last dialog option" do
    without_hint = CODEX_TRUST_PANE.sub(/\n\s*enter continue · esc quit\n/, "\n")

    result = InteractivePromptDetector.detect(without_hint, agent_type: "codex")

    assert result.blocked?
  end

  test "detects Claude Code waiting on an MCP server's URL prompt" do
    result = InteractivePromptDetector.detect(CLAUDE_MCP_URL_PANE, agent_type: "claude_code")

    assert result.blocked?
    assert_equal :claude_mcp_url_prompt, result.prompt_id
    assert_match(/wants to open a URL/, result.message)
    assert_operator result.message.length, :<=, InteractivePromptDetector::MAX_MESSAGE_LENGTH
  end

  # A 60-column pane wraps the URL onto a second line; the title and options stay whole.
  test "detects the MCP URL prompt in a narrow pane" do
    narrow = CLAUDE_MCP_URL_PANE
      .sub("─" * 120, "─" * 60)
      .sub("client_id=urlmock&state=abc123", "client_id=urlmo\n  ck&state=abc123")

    result = InteractivePromptDetector.detect(narrow, agent_type: "claude_code")

    assert_equal :claude_mcp_url_prompt, result.prompt_id
  end

  test "detects Claude Code waiting on an MCP server's input form" do
    result = InteractivePromptDetector.detect(CLAUDE_MCP_FORM_PANE, agent_type: "claude_code")

    assert result.blocked?
    assert_equal :claude_mcp_input_form, result.prompt_id
    assert_match(/requests your input/, result.message)
  end

  # Declined (or answered) and back at the composer: the dialog is history, not the
  # screen the session is on.
  test "does not fire once Claude Code has moved past the MCP prompt" do
    moved_on = "#{CLAUDE_MCP_URL_PANE}#{CLAUDE_CHAT_SCREEN}"

    result = InteractivePromptDetector.detect(moved_on, agent_type: "claude_code")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  test "does not apply the Claude Code MCP signatures to another agent" do
    result = InteractivePromptDetector.detect(CLAUDE_MCP_URL_PANE, agent_type: "codex")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  CLAUDE_2_1_358_PANES.each do |prompt_id, panes|
    test "detects #{prompt_id} as Claude Code 2.1.358 draws it, and not once it is answered" do
      panes.each do |pane|
        result = InteractivePromptDetector.detect(pane, agent_type: "claude_code")

        assert result.blocked?, pane
        assert_equal prompt_id, result.prompt_id
        refute_predicate InteractivePromptDetector.detect("#{pane}#{CLAUDE_CHAT_SCREEN}", agent_type: "claude_code"), :blocked?
      end
    end
  end

  test "detects Claude Code waiting on its cost-threshold notice and names it" do
    result = InteractivePromptDetector.detect(CLAUDE_COST_THRESHOLD_PANE, agent_type: "claude_code")

    assert result.blocked?
    assert_equal :claude_cost_threshold, result.prompt_id
    assert_match(/cost-threshold notice/, result.message)
    assert_match(/You've spent \$5 on the Anthropic API this session/, result.message)
    assert_operator result.message.length, :<=, InteractivePromptDetector::MAX_MESSAGE_LENGTH
  end

  test "does not fire once Claude Code has moved past the cost-threshold notice" do
    moved_on = "#{CLAUDE_COST_THRESHOLD_PANE}#{CLAUDE_CHAT_SCREEN}"

    result = InteractivePromptDetector.detect(moved_on, agent_type: "claude_code")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  # The notice's footer is shared by every Claude Code select dialog; without the
  # notice's own text above it, the pane is some other dialog.
  test "does not take another Claude Code dialog with the same footer for the notice" do
    other = CLAUDE_COST_THRESHOLD_PANE
      .sub("You've spent $5 on the Anthropic API this session.", "Choose a model")
      .sub("Got it, thanks!", "Sonnet")

    result = InteractivePromptDetector.detect(other, agent_type: "claude_code")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  test "does not apply the cost-threshold signature to another agent" do
    result = InteractivePromptDetector.detect(CLAUDE_COST_THRESHOLD_PANE, agent_type: "kiro_cli")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  test "detects Claude Code waiting on its managed-settings approval and names it" do
    result = InteractivePromptDetector.detect(CLAUDE_MANAGED_SETTINGS_PANE, agent_type: "claude_code")

    assert result.blocked?
    assert_equal :claude_managed_settings_approval, result.prompt_id
    assert_match(/Managed settings require approval/, result.message)
    assert_match(/Team or Enterprise claude\.ai login/, result.message)
    assert_operator result.message.length, :<=, InteractivePromptDetector::MAX_MESSAGE_LENGTH
  end

  test "does not fire once Claude Code has moved past the managed-settings approval" do
    moved_on = "#{CLAUDE_MANAGED_SETTINGS_PANE}#{CLAUDE_CHAT_SCREEN}"

    result = InteractivePromptDetector.detect(moved_on, agent_type: "claude_code")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  test "does not apply the managed-settings signature to another agent" do
    result = InteractivePromptDetector.detect(CLAUDE_MANAGED_SETTINGS_PANE, agent_type: "codex")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  test "detects Kiro waiting on its own Question dialog" do
    result = InteractivePromptDetector.detect(KIRO_QUESTION_PANE, agent_type: "kiro_cli")

    assert result.blocked?
    assert_equal :kiro_question, result.prompt_id
    assert_match(/"Question" dialog/, result.message)
    assert_operator result.message.length, :<=, InteractivePromptDetector::MAX_MESSAGE_LENGTH
  end

  # A repeated wait command, no failing call: Kiro still opens the dialog.
  KIRO_REPEATED_COMMAND_PANE = <<~PANE
    • Running: sleep 60
        ╰ exit 0
    #{"─" * 160}
     Question
     I've been trying to use "execute_bash" but it's failed 7 times in a row. I'm clearly stuck in a loop.

     ❯ 1. Cancel
       2. Keep Iterating
    #{"─" * 160}
       esc to cancel · ↑↓ to navigate · ↵ to submit
  PANE

  test "the Kiro dialog's message names the dialog and the last command the agent ran" do
    result = InteractivePromptDetector.detect(KIRO_REPEATED_COMMAND_PANE, agent_type: "kiro_cli")

    assert result.blocked?
    assert_match(/"Question" dialog/, result.message)
    assert_match(/Last command: Running: sleep 60/, result.message)
    assert_match(/Kiro said: "I've been trying/, result.message)
    assert_match(/no call need have failed/, result.message)
    assert_operator result.message.length, :<=, InteractivePromptDetector::MAX_MESSAGE_LENGTH
  end

  # As Kiro 2.34 renders a repeated wait: finished calls as "✓ run", a step summary, and
  # a sentence wrapped over two lines.
  KIRO_RENDERED_REPEAT_PANE = <<~PANE
    ✓ run    sleep 1
    ✓ run    sleep 1
    ▸ 10 steps · ran 10 commands
    #{"─" * 160}
     Question
     I've been using the same tool repeatedly. This might indicate I'm stuck in a
     loop. What would you like me to do?

     ❯ 1. Cancel
       2. Keep Iterating
    #{"─" * 160}
       esc to cancel · ↑↓ to navigate · ↵ to submit
  PANE

  test "the Kiro message quotes the whole wrapped sentence and the command of a rendered call" do
    result = InteractivePromptDetector.detect(KIRO_RENDERED_REPEAT_PANE, agent_type: "kiro_cli")

    assert result.blocked?
    assert_match(/stuck in a loop\. What would you like me to do\?"/, result.message)
    assert_match(/Last command: sleep 1\./, result.message)
    assert_operator result.message.length, :<=, InteractivePromptDetector::MAX_MESSAGE_LENGTH
  end

  test "the Kiro message finds the last command above the tail window" do
    pane = "✓ run    sleep 1\n#{(1..60).map { |i| "    output line #{i}" }.join("\n")}\n#{KIRO_RENDERED_REPEAT_PANE}"
    pane = pane.sub("✓ run    sleep 1\n✓ run    sleep 1\n", "")

    result = InteractivePromptDetector.detect(pane, agent_type: "kiro_cli")

    assert result.blocked?
    assert_match(/Last command: sleep 1\./, result.message)
  end

  test "the Kiro message takes the last command from the raw log when the pane no longer has it" do
    pane = KIRO_RENDERED_REPEAT_PANE.sub("✓ run    sleep 1\n✓ run    sleep 1\n▸ 10 steps · ran 10 commands\n", "")
    log = "✓ run    sleep 1\n▸ 10 steps · ran 10 commands\n› Kiro is working\n"

    result = InteractivePromptDetector.detect(pane, agent_type: "kiro_cli", log: log)

    assert result.blocked?
    assert_match(/Last command: sleep 1\./, result.message)
  end

  test "the Kiro message ignores Kiro's own bullet message and the duration in the raw log" do
    pane = KIRO_RENDERED_REPEAT_PANE.sub("✓ run    sleep 1\n✓ run    sleep 1\n▸ 10 steps · ran 10 commands\n", "")
    log = "✓ run    sleep 1        1.0s\n▸ 10 steps · ran 10 commands\n" \
          "• I've been using the same tool repeatedly. This might indicate I'm stuck in a\nloop.\n"

    result = InteractivePromptDetector.detect(pane, agent_type: "kiro_cli", log: log)

    assert_match(/Last command: sleep 1\./, result.message)
  end

  test "the Kiro message has no command when neither pane nor log has one" do
    pane = KIRO_RENDERED_REPEAT_PANE.sub("✓ run    sleep 1\n✓ run    sleep 1\n▸ 10 steps · ran 10 commands\n", "")

    result = InteractivePromptDetector.detect(pane, agent_type: "kiro_cli", log: "nothing\n")

    assert result.blocked?
    assert_no_match(/Last command/, result.message)
  end

  test "does not fire once Kiro has moved past its Question dialog" do
    moved_on = "#{KIRO_QUESTION_PANE}#{KIRO_WORKING_SCREEN}"

    result = InteractivePromptDetector.detect(moved_on, agent_type: "kiro_cli")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  test "does not apply the Kiro signature to another agent" do
    result = InteractivePromptDetector.detect(KIRO_QUESTION_PANE, agent_type: "claude_code")

    assert_equal false, result.blocked? # rubocop:disable Minitest/RefuteFalse
  end

  test "detects Copilot waiting on its folder-trust dialog" do
    result = InteractivePromptDetector.detect(COPILOT_TRUST_PANE, agent_type: "copilot_cli")

    assert result.blocked?
    assert_equal :copilot_folder_trust, result.prompt_id
    assert_match(/trustedFolders/, result.message)
  end

  test "does not fire once Copilot has moved past its folder-trust dialog" do
    moved_on = "#{COPILOT_TRUST_PANE}● Folder /workspace has been added to trusted folders.\n❯\n"

    refute_predicate InteractivePromptDetector.detect(moved_on, agent_type: "copilot_cli"), :blocked?
    refute_predicate InteractivePromptDetector.detect(COPILOT_TRUST_PANE, agent_type: "codex"), :blocked?
  end

  # Antigravity CLI 1.5.13, captured on staging with /workspace left out of
  # trustedWorkspaces: the `-i` prompt waits behind the dialog.
  def antigravity_trust_pane = file_fixture("terminal_panes/antigravity_cli/workspace_trust.txt").read

  test "detects Antigravity waiting on its workspace-trust dialog" do
    result = InteractivePromptDetector.detect(antigravity_trust_pane, agent_type: "antigravity_cli")

    assert result.blocked?
    assert_equal :antigravity_workspace_trust, result.prompt_id
    assert_match(/trustedWorkspaces/, result.message)
  end

  test "detects Antigravity waiting on its first-run onboarding" do
    pane = "Welcome to Antigravity CLI!\nChoose your color scheme:\n  > terminal\n    light\n    dark\n" \
           "    [Next]\n  ↑/↓ Navigate · enter Confirm\n#{' ' * 89}auto · Gemini 3.8 Flash · high\n"

    result = InteractivePromptDetector.detect(pane, agent_type: "antigravity_cli")

    assert result.blocked?
    assert_equal :antigravity_onboarding, result.prompt_id
  end

  test "an Antigravity screen at rest is not a dialog" do
    idle = file_fixture("terminal_panes/antigravity_cli/turn_ended.txt").read

    refute_predicate InteractivePromptDetector.detect(idle, agent_type: "antigravity_cli"), :blocked?
    refute_predicate InteractivePromptDetector.detect(antigravity_trust_pane, agent_type: "codex"), :blocked?
  end

  test "reports healthy for ordinary output and for nothing at all" do
    assert_equal false, InteractivePromptDetector.detect(CODEX_CHAT_SCREEN, agent_type: "codex").blocked? # rubocop:disable Minitest/RefuteFalse
    assert_equal false, InteractivePromptDetector.detect(CLAUDE_CHAT_SCREEN, agent_type: "claude_code").blocked? # rubocop:disable Minitest/RefuteFalse
    assert_equal false, InteractivePromptDetector.detect("Running 42 tests...").blocked? # rubocop:disable Minitest/RefuteFalse
    assert_equal false, InteractivePromptDetector.detect(nil).blocked? # rubocop:disable Minitest/RefuteFalse
    assert_equal false, InteractivePromptDetector.detect("").blocked? # rubocop:disable Minitest/RefuteFalse
  end
end
