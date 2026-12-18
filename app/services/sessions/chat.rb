# frozen_string_literal: true

module Sessions
  # A chat-interface session's conversation: what the person asked, what the agent answered
  # and what it did on the way, as its Sessions::Chat::Bridge recorded it. A session that
  # runs its CLI's own TUI is shown as that terminal and has no chat.
  #
  # Every entry is one of these, in order (`at` is an ISO time or nil):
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
  #
  # Beside the entries, a read carries the commands the CLI takes after a `/` ({ name,
  # description, hint }), as it last listed them, or nil when the read saw no list.
  module Chat
    Parsed = Data.define(:entries, :updates, :commands) do
      def initialize(entries:, updates: [], commands: nil) = super
    end

    def self.transcript_for_session(session)
      BridgeTranscript if session.chat_interface?
    end

    def self.session_supported?(session) = transcript_for_session(session).present?
  end
end
