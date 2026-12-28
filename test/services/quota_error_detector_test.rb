# frozen_string_literal: true

require "test_helper"

class QuotaErrorDetectorTest < ActiveSupport::TestCase
  # --- quota_error? predicate ---

  test "returns false for blank text" do
    result = QuotaErrorDetector.detect(nil)
    assert_not result.quota_error?
  end

  test "returns false for empty string" do
    result = QuotaErrorDetector.detect("")
    assert_not result.quota_error?
  end

  test "returns false for unrelated error text" do
    result = QuotaErrorDetector.detect("Connection timeout: could not reach server")
    assert_not result.quota_error?
  end

  # --- Anthropic patterns ---

  test "detects anthropic credit balance error (with 'is')" do
    result = QuotaErrorDetector.detect("Error: Your credit balance is too low to complete this request")
    assert result.quota_error?
    assert_equal :anthropic, result.provider
  end

  test "detects anthropic credit balance error (without 'is', real CLI format)" do
    result = QuotaErrorDetector.detect("Credit balance too low · Add funds: https://platform.claude.com/settings/billing")
    assert result.quota_error?
    assert_equal :anthropic, result.provider
  end

  test "detects anthropic add funds URL" do
    result = QuotaErrorDetector.detect("Add funds: https://platform.claude.com/settings/billing")
    assert result.quota_error?
    assert_equal :anthropic, result.provider
  end

  test "detects anthropic insufficient_quota" do
    result = QuotaErrorDetector.detect("API error: insufficient_quota")
    assert result.quota_error?
    assert_equal :anthropic, result.provider
  end

  test "detects anthropic billing_hard_limit" do
    result = QuotaErrorDetector.detect("Request blocked: billing_hard_limit reached")
    assert result.quota_error?
    assert_equal :anthropic, result.provider
  end

  test "anthropic match is case insensitive" do
    result = QuotaErrorDetector.detect("YOUR CREDIT BALANCE IS TOO LOW")
    assert result.quota_error?
    assert_equal :anthropic, result.provider
  end

  test "detects the Claude subscription stops, but not a model-scoped limit it can carry on from" do
    [ "You've hit your 5-hour limit · resets 3pm (Europe/Berlin)", "You’ve hit your weekly limit · resets Nov 9",
      "You've hit your session limit · resets 11am", "You've hit your usage credit limit" ].each do |line|
      result = QuotaErrorDetector.detect(line, agent_type: "claude_code")
      assert result.quota_error?, line
      assert_equal :anthropic, result.provider
    end
    assert_not QuotaErrorDetector.detect("You've hit your Opus limit · resets Nov 9", agent_type: "claude_code").quota_error?
  end

  test "detects claude.ai individual spend limit message" do
    text = "You've hit your individual spend limit · ask your admin to raise it at claude.ai/settings/usage"
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :anthropic, result.provider
    assert_equal text, result.message
  end

  test "extracts individual spend limit line from terminal capture" do
    text = <<~TEXT
      claude --dangerously-skip-permissions "$AGENT_PROMPT"
      You've hit your individual spend limit · ask your admin to raise it at claude.ai/settings/usage?from=cc_cli_limit_message
      /rate-limit-options
    TEXT
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :anthropic, result.provider
    assert_includes result.message, "individual spend limit"
  end

  test "detects anthropic workspace API usage limits (claude CLI 400 error)" do
    text = "API Error: 400 You have reached your specified workspace API usage limits. You will regain access on 2026-09-01 at 00:00 UTC."
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :anthropic, result.provider
    assert_equal text, result.message
  end

  # --- OpenAI patterns ---

  test "detects openai quota exceeded" do
    result = QuotaErrorDetector.detect("You exceeded your current quota, please check your plan and billing details")
    assert result.quota_error?
    assert_equal :openai, result.provider
  end

  test "detects openai codex quota exceeded message" do
    text = <<~TEXT
      codex --yolo
      Quota exceeded. Check your plan and billing details.
      codex@abc123:/workspace$
    TEXT

    result = QuotaErrorDetector.detect(text)

    assert result.quota_error?
    assert_equal :openai, result.provider
    assert_equal "Quota exceeded. Check your plan and billing details.", result.message
  end

  test "detects the Codex plan usage limit with either apostrophe" do
    [ "■ You’ve hit your usage limit. Upgrade to Plus to continue using Codex (https://chatgpt.com/explore/plus), or try again at 3:05 PM.",
      "You've hit your usage limit. To get more access now, send a request to your admin" ].each do |line|
      result = QuotaErrorDetector.detect(line, agent_type: "codex")
      assert result.quota_error?, line
      assert_equal :openai, result.provider
    end
  end

  test "detects the Codex API spend limits and the workspace owner's limits" do
    [ "Your API key has reached its spend limit.",
      "Your API organization has reached its spend limit.",
      "Usage limit reached. You've reached your usage limit. Increase your limits to continue using codex.",
      "You're out of credits. Your workspace is out of credits. Add credits to continue using Codex.",
      "You've reached your spend limit.", "You’ve reached your spend limit." ].each do |line|
      result = QuotaErrorDetector.detect(line, agent_type: "codex")
      assert result.quota_error?, line
      assert_equal :openai, result.provider
    end
  end

  test "detects openai insufficient_credits" do
    result = QuotaErrorDetector.detect("Error: insufficient_credits — add more credits to continue")
    assert result.quota_error?
    assert_equal :openai, result.provider
  end

  test "detects openai quota_exceeded keyword" do
    result = QuotaErrorDetector.detect("error_code: quota_exceeded")
    assert result.quota_error?
    assert_equal :openai, result.provider
  end

  # --- Gemini patterns ---

  test "detects gemini RESOURCE_EXHAUSTED status" do
    result = QuotaErrorDetector.detect('{"status":"RESOURCE_EXHAUSTED","message":"Too many requests"}')
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects the Antigravity CLI's exhausted model quota as a Google quota stop" do
    result = QuotaErrorDetector.detect("  ⎿  You have exhausted your quota on this model.", agent_type: "antigravity_cli")
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects Gemini CLI's daily quota stop" do
    result = QuotaErrorDetector.detect("You have exhausted your daily quota on this model.", agent_type: "gemini_cli")
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects the Antigravity CLI's AI credits message as a Google quota stop" do
    result = QuotaErrorDetector.detect("Error: Your AI credits balance is too low to continue.")
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects the Antigravity CLI's empty prepaid wallet as a Google quota stop" do
    result = QuotaErrorDetector.detect("Your organization is out of prepaid AI credits. Contact your administrator to add more credits.",
                                       agent_type: "antigravity_cli")
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects gemini resource exhausted message" do
    result = QuotaErrorDetector.detect("Resource has been exhausted (e.g. check quota).")
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects gemini generativelanguage quota metric" do
    text = "Quota exceeded for metric: generativelanguage.googleapis.com/generate_content_free_tier_requests, limit: 20"
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :gemini, result.provider
    assert_equal text, result.message
  end

  test "detects gemini quota message with generativelanguage hint" do
    text = "You exceeded your current quota, please check your plan and billing details. Quota exceeded for metric: generativelanguage.googleapis.com/generate_content_requests"
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects gemini cli 429 API error format" do
    text = '[API Error: got status: 429 Too Many Requests. {"error":{"message":"Resource has been exhausted"}}]'
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :gemini, result.provider
  end

  test "detects gemini cli usage limit reached for pro models" do
    text = <<~TEXT
      gemini --model gemini-3.1-pro-preview --yolo
      Usage limit reached for all Pro models.
      /stats model for usage details
      /model to switch models.
    TEXT

    result = QuotaErrorDetector.detect(text)

    assert result.quota_error?
    assert_equal :gemini, result.provider
    assert_equal "Usage limit reached for all Pro models.", result.message
  end

  test "detects gemini cli AI Studio quota increase hint" do
    text = "Please wait and try again later. To increase your limits, request a quota increase through AI Studio, or switch to another /auth method"
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :gemini, result.provider
    assert_equal text, result.message
  end

  test "extracts gemini quota line from terminal capture" do
    text = <<~TEXT
      gemini --yolo
      ✕ [API Error: got status: 429 Too Many Requests. {"error":{"message":"Resource has been exhausted (e.g. check quota)."}}]
      gemini@abc123:/workspace$
    TEXT

    result = QuotaErrorDetector.detect(text)

    assert result.quota_error?
    assert_equal :gemini, result.provider
    assert_includes result.message, "429 Too Many Requests"
  end

  # --- Cursor patterns ---

  test "detects cursor normal usage limit message" do
    result = QuotaErrorDetector.detect("Error: You've reached your normal usage limit.")
    assert result.quota_error?
    assert_equal :cursor, result.provider
    assert_equal "Error: You've reached your normal usage limit.", result.message
  end

  test "detects cursor out of usage admin message" do
    text = "You're out of usage. Ask your admin to increase your limit to continue."
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :cursor, result.provider
    assert_equal text, result.message
  end

  # --- xAI / Grok ---

  test "detects grok out-of-credits message" do
    text = "You are out of credits or over your spending limit. Add credits and retry."
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :xai, result.provider
    assert_equal text, result.message
  end

  test "detects grok plan rate-limit message" do
    result = QuotaErrorDetector.detect("Rate limited — You've hit the rate limit for your plan.")
    assert result.quota_error?
    assert_equal :xai, result.provider
  end

  test "detects grok weekly and free usage limit messages" do
    %w[weekly free].each do |kind|
      text = kind == "weekly" ? "You hit your weekly limit." : "You hit your free usage limit."
      result = QuotaErrorDetector.detect(text)
      assert result.quota_error?, "Expected #{text.inspect} to be a quota error"
      assert_equal :xai, result.provider
    end
  end

  test "detects grok free Grok Build limit message" do
    text = "You've reached your free Grok Build usage limit for now. Get SuperGrok for much higher limits, or try again later"
    result = QuotaErrorDetector.detect(text)
    assert result.quota_error?
    assert_equal :xai, result.provider
  end

  test "detects grok plan credit limit and spending cap messages" do
    [ "You've hit the credit limit for your plan.", "You've hit your spending cap.",
      "You’ve hit the credit limit for your plan.", "You’ve hit your spending cap.",
      "You’ve hit the rate limit for your plan." ].each do |text|
      result = QuotaErrorDetector.detect(text, agent_type: "grok")
      assert result.quota_error?, text
      assert_equal :xai, result.provider
    end
  end

  test "detects grok usage balance exhausted classification" do
    result = QuotaErrorDetector.detect("request failed: usage balance exhausted")
    assert result.quota_error?
    assert_equal :xai, result.provider
  end

  # --- Kiro ---

  # Kiro exits 1 for every failure, so the rendered message is the only signal that
  # separates "out of credits" from "bad flag".
  test "detects kiro usage window and overage limit messages" do
    [
      "You've reached your hourly usage limit. Please return soon to continue building.",
      "You've reached your daily usage limit. Please return tomorrow to continue building.",
      "You've reached your weekly usage limit. Please return next week to continue building.",
      "You've reached your monthly usage limit. Please return next month to continue building.",
      "You've reached your usage limit. Thanks for using Kiro - please return soon to continue building.",
      "You've reached your overage limit",
      "You've reached the monthly limit of 10,000 requests"
    ].each do |text|
      result = QuotaErrorDetector.detect(text, agent_type: "kiro_cli")

      assert result.quota_error?, "Expected #{text.inspect} to be a quota error"
      assert_equal :kiro, result.provider
    end
  end

  # Copilot CLI 1.0.108's limit messages, read from its bundle.
  test "detects copilot account and session limits for a copilot session only" do
    [
      "You've hit your rate limit.",
      "You've reached your weekly rate limit.",
      "You've hit your session rate limit.",
      "The session reached its 50 AI credits. Increase or remove the session limit to continue."
    ].each do |text|
      result = QuotaErrorDetector.detect(text, agent_type: "copilot_cli")

      assert result.quota_error?, "Expected #{text.inspect} to be a quota error"
      assert_equal :github_copilot, result.provider
      refute_predicate QuotaErrorDetector.detect(text, agent_type: "claude_code"), :quota_error?
    end
  end

  # continueOnAutoMode switches to Auto on a model's own limit, so that line is not a stop.
  test "a copilot model rate limit is not a quota stop" do
    refute_predicate QuotaErrorDetector.detect("You've hit the rate limit for this model.", agent_type: "copilot_cli"), :quota_error?
  end

  # OpenCode 2.5.1's own limit messages (core/src/session/to-session-error.ts), plus the
  # providers' messages it passes through.
  test "detects OpenCode's limits and its providers' limits for an OpenCode session" do
    [
      "ChatGPT usage limit reached. Check ChatGPT Settings → Usage for details.",
      "OpenCode Go usage limit reached. Switch to a free model, or turn on Extra Usage on the Go page in OpenCode Console to keep going.",
      "Free usage limit reached. Connect a provider or subscribe to OpenCode Go to keep going, or switch models.",
      "Workspace usage limit reached. Model use is paused until the limit resets.",
      "personal-team-blocked:spending-limit"
    ].each do |text|
      result = QuotaErrorDetector.detect(text, agent_type: "opencode")

      assert result.quota_error?, "Expected #{text.inspect} to be a quota error"
      assert_equal :opencode, result.provider
    end
    assert_predicate QuotaErrorDetector.detect("You've hit your usage limit", agent_type: "opencode"), :quota_error?
    refute_predicate QuotaErrorDetector.detect("Workspace usage limit reached. Model use is paused until the limit resets.", agent_type: "claude_code"), :quota_error?
  end

  test "extracts kiro quota line from terminal capture" do
    text = <<~TEXT
      kiro@abc123:/workspace$
      kiro-cli chat --trust-all-tools
      You've reached your monthly usage limit. Please return next month to continue building.
      kiro@abc123:/workspace$
    TEXT

    result = QuotaErrorDetector.detect(text)

    assert result.quota_error?
    assert_equal :kiro, result.provider
  end

  test "extracts grok quota line from terminal capture" do
    text = <<~TEXT
      grok@abc123:/workspace$
      grok --yolo "$AGENT_PROMPT"
      Purchase credits to keep using Grok Build
      grok@abc123:/workspace$
    TEXT

    result = QuotaErrorDetector.detect(text)

    assert result.quota_error?
    assert_equal :xai, result.provider
    assert_equal "Purchase credits to keep using Grok Build", result.message
  end

  test "extracts cursor usage limit line from terminal capture" do
    text = <<~TEXT
      agent --force
      Error: You've reached your normal usage limit.
      You're out of usage. Ask your admin to increase your limit to continue.
    TEXT

    result = QuotaErrorDetector.detect(text)

    assert result.quota_error?
    assert_equal :cursor, result.provider
    assert_equal "Error: You've reached your normal usage limit.", result.message
  end

  # --- Result fields ---

  test "result message is the matching line, not the full input" do
    message = "API error: insufficient_quota for this user"
    result = QuotaErrorDetector.detect(message)
    assert_equal message, result.message
  end

  test "extracts matching line from large terminal capture" do
    text = <<~TEXT
      claude@abc123:/workspace$
      claude "$AGENT_PROMPT"
      Credit balance too low · Add funds: https://platform.claude.com/settings/billing
      claude@abc123:/workspace$
    TEXT

    result = QuotaErrorDetector.detect(text)

    assert result.quota_error?
    assert_equal "Credit balance too low · Add funds: https://platform.claude.com/settings/billing",
                 result.message
  end

  test "non-matching result has nil provider and nil message" do
    result = QuotaErrorDetector.detect("some random error")
    assert_not result.quota_error?
    assert_nil result.provider
    assert_nil result.message
  end

  # --- Scoping to the session's own agent, and to the current screen (task #195) ---
  #
  # Pattern text below is split with `phrase` so this file's new tests never match a
  # pattern themselves when an agent reads or greps them in its terminal.

  def phrase(*parts) = parts.join

  test "agent_type limits detection to that agent's provider" do
    gemini_status = phrase("{\"status\": \"RESOURCE_EXH", "AUSTED\"}")

    assert_equal :gemini, QuotaErrorDetector.detect(gemini_status, agent_type: "gemini_cli").provider
    assert_equal :gemini, QuotaErrorDetector.detect(gemini_status, agent_type: "antigravity_cli").provider
    assert_not QuotaErrorDetector.detect(gemini_status, agent_type: "kiro_cli").quota_error?
    assert_not QuotaErrorDetector.detect(gemini_status, agent_type: "codex").quota_error?
  end

  test "an OpenAI identifier in a Kiro session's grep output is not a quota error" do
    grep_line = phrase("app/frontend/pages/Projects/WorkflowRuns/ShowPage.tsx:442:  {run.failureReason === 'quo",
                       "ta_exc", "eeded' && (")

    assert_not QuotaErrorDetector.detect(grep_line, agent_type: "kiro_cli").quota_error?
    assert_not QuotaErrorDetector.detect_on_screen(grep_line, agent_type: "kiro_cli").quota_error?
    assert_equal :openai, QuotaErrorDetector.detect(grep_line, agent_type: "codex").provider
  end

  test "without an agent_type, or with one it does not know, every provider is matched" do
    anthropic_code = phrase("insufficient_qu", "ota")

    assert_equal :anthropic, QuotaErrorDetector.detect(anthropic_code).provider
    assert_equal :anthropic, QuotaErrorDetector.detect(anthropic_code, agent_type: "a_future_cli").provider
  end

  test "every agent type is mapped to a provider" do
    assert_equal AgentCredentialsService::ADAPTERS.keys.sort, QuotaErrorDetector::AGENT_PROVIDERS.keys.sort
    assert_empty QuotaErrorDetector::AGENT_PROVIDERS.values - QuotaErrorDetector::PATTERNS.keys
  end

  test "detect_on_screen finds the session's own message on the pane's trailing block" do
    pane = [ "● Thinking...", phrase("You have reached your mon", "thly usage lim", "it."), "", "", "" ].join("\n")

    result = QuotaErrorDetector.detect_on_screen(pane, agent_type: "kiro_cli")

    assert result.quota_error?
    assert_equal :kiro, result.provider
    assert_equal phrase("You have reached your mon", "thly usage lim", "it."), result.message
  end

  test "detect_on_screen ignores the session's own message once it has scrolled above the current screen" do
    pane = [
      phrase("You have reached your mon", "thly usage lim", "it."),
      *Array.new(QuotaErrorDetector::TAIL_LINES) { |i| "test #{i} passed" }
    ].join("\n")

    assert QuotaErrorDetector.detect(pane, agent_type: "kiro_cli").quota_error?
    assert_not QuotaErrorDetector.detect_on_screen(pane, agent_type: "kiro_cli").quota_error?
  end

  test "detect_on_screen does not count blank padding lines against the current screen" do
    pane = [ phrase("Credit bal", "ance too low"), *Array.new(QuotaErrorDetector::TAIL_LINES * 2, "") ].join("\n")

    assert QuotaErrorDetector.detect_on_screen(pane, agent_type: "claude_code").quota_error?
  end

  test "detect_on_screen reads a pane holding an invalid UTF-8 sequence" do
    pane = "\xFF partial\n#{phrase('Credit bal', 'ance too low')}\n".b

    assert QuotaErrorDetector.detect_on_screen(pane, agent_type: "claude_code").quota_error?
  end

  test "detect_on_screen returns false for a blank pane" do
    assert_not QuotaErrorDetector.detect_on_screen(nil, agent_type: "kiro_cli").quota_error?
    assert_not QuotaErrorDetector.detect_on_screen("\n\n", agent_type: "kiro_cli").quota_error?
  end
end
