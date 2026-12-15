# frozen_string_literal: true

module Sessions
  # A session shown as a conversation instead of a terminal: what the person asked,
  # what the agent answered and what it did on the way, read from the agent CLI's own
  # transcript. Only runtimes whose transcript has a parser here get the view.
  #
  # Every parser returns the same entries, in order (`at` is the CLI's ISO time or nil):
  #   message   — id, role ("user" | "agent"), text (markdown for the agent)
  #   thinking  — id, text
  #   tool      — id, kind (command | write | read | search | web | agent | other), name (the
  #               CLI's own tool name; MCP tools as "mcp__<server>__<tool>"), summary (what it
  #               acts on, a few words), detail (the command, prompt or input), diff (for
  #               writes: one line per changed line, starting "+" or "-"), status (running |
  #               done | failed), output
  #   plan      — id, items [{ text, status (pending | in_progress | completed) }]
  #   notice    — id, text: something the person should know that nobody said
  #
  # An id belongs to its entry for good: a later read that returns it again replaces it. An
  # update (id, status, output) finishes a tool call returned by an earlier read.
  module Chat
    # reread: this piece cannot be understood alone — it takes back earlier lines (a CLI's
    # /rewind) or builds on state they set up — so a reader that kept an earlier piece must
    # read the whole transcript again.
    Parsed = Data.define(:entries, :updates, :reread) do
      def initialize(entries:, updates: [], reread: false) = super
    end

    TRANSCRIPTS = {
      "claude_code" => ClaudeCodeTranscript,
      "codex" => CodexTranscript,
      "kiro_cli" => KiroTranscript,
      "copilot_cli" => CopilotTranscript,
      "antigravity_cli" => AntigravityTranscript,
      "gemini_cli" => GeminiTranscript,
      "grok" => GrokTranscript,
      "cursor_cli" => CursorTranscript,
      "opencode" => OpencodeTranscript
    }.freeze

    def self.transcript_for(agent_type) = TRANSCRIPTS[agent_type.to_s]

    def self.supported?(agent_type) = TRANSCRIPTS.key?(agent_type.to_s)

    # A chat-interface session's conversation is what its bridge recorded, whatever the CLI.
    def self.transcript_for_session(session)
      session.chat_interface? ? BridgeTranscript : transcript_for(session.agent_type)
    end

    def self.session_supported?(session) = transcript_for_session(session).present?
  end
end
