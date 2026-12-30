# frozen_string_literal: true

require "test_helper"

class AuthErrorDetectorTest < ActiveSupport::TestCase
  test "returns false for blank text" do
    assert_not AuthErrorDetector.detect(nil).auth_error?
    assert_not AuthErrorDetector.detect("").auth_error?
  end

  test "returns false for unrelated output" do
    assert_not AuthErrorDetector.detect("Running tests… 42 assertions, 0 failures").auth_error?
  end

  test "does not fire on ordinary mentions of login" do
    text = "I added a login form to app/frontend/pages/Login.tsx and wired the login route."
    assert_not AuthErrorDetector.detect(text).auth_error?
  end

  test "detects the Claude Code expired-login banner" do
    result = AuthErrorDetector.detect("Login expired · Please run /login")
    assert result.auth_error?
    assert_equal "Login expired · Please run /login", result.message
  end

  test "detects an invalid Claude API key" do
    assert AuthErrorDetector.detect("Invalid API key · Please run /login").auth_error?
  end

  test "detects a CLI instructing a fresh login" do
    assert AuthErrorDetector.detect("Not authenticated. Please run `codex login` to continue.").auth_error?
    assert AuthErrorDetector.detect("run cursor-agent login").auth_error?
    assert AuthErrorDetector.detect("Error: Authentication required. Please run 'agent login' first").auth_error?
    assert_not AuthErrorDetector.detect("Next I will run agent login checks for the new form.").auth_error?
  end

  test "detects Grok telling the user to sign in again" do
    assert AuthErrorDetector.detect("rejected. Run /login to re-authenticate, then resend your message.").auth_error?
  end

  test "detects an OAuth-level rejection" do
    assert AuthErrorDetector.detect("token refresh failed: invalid_grant").auth_error?
    assert AuthErrorDetector.detect("OAuth token has expired").auth_error?
  end

  test "detects Codex reporting a dead refresh token" do
    assert AuthErrorDetector.detect("Your access token could not be refreshed because your refresh token has expired.").auth_error?
    assert AuthErrorDetector.detect("Your access token could not be refreshed because your refresh token was already used.").auth_error?
    assert AuthErrorDetector.detect("■ Your access token could not be refreshed. Please log out and sign in again. (code -32603)").auth_error?
  end

  test "detects the Antigravity CLI telling the user to sign in again" do
    assert AuthErrorDetector.detect("Please log out (/logout) and log back in (/login).").auth_error?
    assert AuthErrorDetector.detect("Please log out (/logout) and log back in.").auth_error?
  end

  test "detects the Antigravity CLI refused at startup, but not its outage message" do
    line = "  ⎿  Eligibility check failed: UNAUTHENTICATED (code 401): Request had invalid authentication credentials."
    assert AuthErrorDetector.detect(line).auth_error?
    assert_not AuthErrorDetector.detect("Eligibility check failed: UNAVAILABLE (code 503): The service is currently unavailable.").auth_error?
  end

  # Copilot CLI 1.0.108, measured with a revoked token (TUI and -p) and with a classic PAT.
  test "detects a Copilot token it cannot use" do
    assert AuthErrorDetector.detect("Authentication token found but could not be validated.").auth_error?
    assert AuthErrorDetector.detect("Error: Classic Personal Access Tokens (ghp_) are not supported by Copilot.").auth_error?
  end

  # OpenCode 2.4.6, from its provider plugins and a session run on a revoked Anthropic key.
  test "detects an OpenCode sign-in the provider refused" do
    assert AuthErrorDetector.detect("This ChatGPT sign-in has expired or was revoked. Connect again.").auth_error?
    assert AuthErrorDetector.detect("Reconnect OpenCode Console to continue").auth_error?
    assert AuthErrorDetector.detect("     Error: invalid x-api-key").auth_error?
  end

  # A session on a LiteLLM proxy (OpenCode 2.5.1) after the proxy's key changed.
  test "detects a key a LiteLLM proxy no longer accepts" do
    pane = "Error: Authentication Error, Invalid proxy server token passed. The key\n" \
           "does not match the master key, and no database is configured to look up"

    assert AuthErrorDetector.detect(pane).auth_error?
  end

  test "detects Cursor back at its sign-in screen and a refused API key" do
    assert AuthErrorDetector.detect("Cursor Agent v2026.12.02-5c6ebdc\n\nPress any key to log in...").auth_error?
    assert AuthErrorDetector.detect("Bad request (400): invalid-argument: Incorrect API key provided: xai-****").auth_error?
  end

  test "detects a dead Gemini API key" do
    assert AuthErrorDetector.detect("API key not valid. Please pass a valid API key.").auth_error?
  end

  test "match is case insensitive" do
    assert AuthErrorDetector.detect("LOGIN EXPIRED").auth_error?
  end

  test "reports the matching line out of a full pane dump" do
    pane = <<~PANE
      $ claude
      Welcome back
      Login expired · Please run /login
      >
    PANE

    assert_equal "Login expired · Please run /login", AuthErrorDetector.detect(pane).message
  end

  test "truncates a very long matching line" do
    result = AuthErrorDetector.detect("Login expired #{'x' * 600}")
    assert_equal AuthErrorDetector::MAX_MESSAGE_LENGTH + 1, result.message.length
    assert result.message.end_with?("…")
  end

  test "matches an auth banner in a binary log" do
    text = "\xFFnoise\nLogin expired · Please run /login\n".b
    result = AuthErrorDetector.detect(text)

    assert result.auth_error?
    assert_equal "Login expired · Please run /login", result.message
  end

  test "does not raise on a binary log with no auth banner" do
    assert_not AuthErrorDetector.detect("\xFFstill working\n".b).auth_error?
  end
end
