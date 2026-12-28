# frozen_string_literal: true

# Recognises an agent CLI reporting that its login is no longer usable.
#
# A dead credential is not an error the container can report: the CLI prints a banner,
# renders its prompt and waits for a human who is not there. The session then produces no
# further output and is reaped by the no-output watchdog 30 minutes later — as "no output",
# which says nothing about why. Of 355 such sessions in the 14 days to 2026-09-17, 138 (41%)
# carried one of these banners.
#
# So this is the counterpart of QuotaErrorDetector: same shape, same call sites, different
# cause. Both read the terminal log, because the terminal is the only place the CLI says it.
#
# The patterns are deliberately narrow — an auth verdict fails a workflow step and condemns a
# credential, so a false positive is expensive. `claude` and `gemini` lines are copied from
# production terminal logs; the rest are the shapes every CLI shares (an OAuth error code, a
# "run <cli> login" instruction), not invented vendor prose.
class AuthErrorDetector
  MAX_MESSAGE_LENGTH = 500

  PATTERNS = [
    # Claude Code, observed verbatim in production logs.
    /Login expired/i,
    /Please run \/login/i,
    /Invalid API key · Please run \/login/i,
    # Any CLI telling the user to log in again. The CLI name is bounded so a prompt that
    # merely mentions a login (an agent reading auth code, say) does not match.
    # `agent` is Cursor's own name for its CLI ("Please run 'agent login' first"), an ordinary
    # word too, so it counts only in quotes.
    /run ['"`]?(?:claude|codex|cursor-agent|cursor|gemini|grok|kiro|kiro-cli|agy|opencode) (?:auth )?login/i,
    /run ['"`]agent login['"`]/i,
    # OAuth-level rejections, printed by the CLI when a refresh or an API call is refused.
    /invalid_grant/i,
    /OAuth token (?:has )?expired/i,
    /\brefresh token (?:is |has |was )?(?:invalid|expired|revoked|already used)/i,
    # Codex 0.166 (PR openai/codex#57304) drops the reason from its startup line:
    # "Your access token could not be refreshed. Please log out and sign in again."
    /Your access token could not be refreshed/i,
    # Google's own wording for a dead API key (gemini_cli), observed in production.
    /API key not valid\. Please pass a valid API key/i,
    /\bAPI key expired\b/i,
    # Antigravity CLI 1.3.1, read from the binary: since 1.2.5 it signs the user out when
    # Google refuses a refresh and prints this instead of a "run … login" line. 1.6 drops
    # the "(/login)".
    %r{log out \(/logout\) and log back in}i,
    # Antigravity CLI 1.4.7–1.5.0 at startup with a dead access token that has not expired
    # yet. The status is required: the same prefix carries a transient outage.
    /Eligibility check failed: UNAUTHENTICATED/,
    # Cursor CLI's sign-in screen, which is where it lands when the stored token is refused.
    /Press any key to log in\.\.\./,
    # Grok 1.0.116 on a login xAI no longer accepts.
    %r{Run /login to re-authenticate},
    # The OpenAI-compatible API's refusal of a dead key (Grok 1.0.98 on an xAI API key).
    /Incorrect API key provided/,
    # Copilot CLI 1.0.108 with a revoked or invalid token, in the TUI and with -p.
    /Authentication token found but could not be validated/,
    /Classic Personal Access Tokens \(ghp_\) are not supported by Copilot/,
    # OpenCode 2.5.1, read from its provider plugins: a renewal the vendor refused, and the
    # vendors' own refusals of a dead key or token that it prints as they come.
    /This ChatGPT sign-in has expired or was revoked/,
    /This ChatGPT connection is no longer valid/,
    /Reconnect OpenCode Console to continue/,
    /GitLab API key is missing/,
    /Invalid OAuth access token/,
    /invalid x-api-key/,
    # A LiteLLM proxy refusing a key it does not know (measured on its main-stable image).
    /Invalid proxy server token passed/
  ].freeze

  Result = Struct.new(:auth_error, :message, keyword_init: true) do
    def auth_error? = auth_error
  end

  def self.detect(text)
    text = normalize(text)
    return Result.new(auth_error: false) if text.blank?
    return Result.new(auth_error: false) unless PATTERNS.any? { |pat| text.match?(pat) }

    Result.new(auth_error: true, message: extract_message(text))
  end

  def self.extract_message(text)
    text = normalize(text)
    lines = text.lines.map(&:strip).reject(&:empty?)
    matching_line = lines.find { |line| PATTERNS.any? { |pat| line.match?(pat) } }
    return truncate(matching_line) if matching_line

    PATTERNS.each do |pat|
      match = text.match(pat)
      return truncate(match[0]) if match
    end

    truncate(text)
  end

  # Callers hand over terminal bytes, not text: a stored log is ASCII-8BIT, and a
  # live pane can hold an invalid UTF-8 sequence. The "·" pattern above is a UTF-8
  # regexp, so either input raises out of String#match? (CompatibilityError, or
  # ArgumentError for an invalid sequence) before a verdict is reached.
  def self.normalize(text)
    text.to_s.dup.force_encoding(Encoding::UTF_8).scrub
  end

  def self.truncate(message)
    return message if message.length <= MAX_MESSAGE_LENGTH

    "#{message[0, MAX_MESSAGE_LENGTH]}…"
  end
  private_class_method :normalize, :truncate
end
