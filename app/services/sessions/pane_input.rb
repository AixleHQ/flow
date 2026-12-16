# frozen_string_literal: true

module Sessions
  # Types a message into a session's agent pane and submits it, the way a person at the
  # terminal would. Sessions::AuthPause sends its resume prompt with it,
  # Sessions::Checks::TurnEnd its reminder, Pages::Delivery its prompt and Sessions::ChatInput
  # what a person writes in a chat session's chat.
  #
  # The text and its `Enter` go in one tmux invocation (`send-keys -l TEXT ; … ; send-keys Enter`).
  # Two execs could fail between them and leave the text as an unsent draft in the prompt box,
  # where it hides the idle prompt from TurnEndDetector and nothing submits it.
  #
  # The pause before `Enter` is for Copilot CLI (measured on 1.0.108): a message of reminder
  # length arriving in one burst is taken for a paste, and an `Enter` right behind it lands
  # inside the paste and is dropped, so the message stays a draft. 0.1 s was enough; with no
  # pause a 150-character message never submitted.
  module PaneInput
    TARGET = "agent"
    SUBMIT_PAUSE = "sleep 0.2"
    # As AgentSessionStrategy's prompt paste waits before its Enter.
    PASTE_PAUSE = "sleep 1"
    PASTE_BUFFER = "aixle-input"
    KEY_PAUSE = "sleep 0.3"
    EXEC_TIMEOUT = 15

    # `-l` sends the text literally, so tmux does not read words in it as key names, and
    # `--` keeps a message that starts with "-" from being read as a flag. The standalone
    # ";" arguments separate the tmux commands.
    #
    # Text with a line break or a tab goes in as a bracketed paste (`paste-buffer -p`)
    # instead: typed, each newline is an Enter that sends the lines before it on their own,
    # and a tab is the CLI's completion key. tmux brackets a paste only for a program that
    # turned bracketed paste on (`bracket_paste_flag`), as Sessions::Chat::Bridge does.
    def self.command(text)
      text = text.to_s
      return typed(text) unless pasted?(text)

      [ "tmux", "set-buffer", "-b", PASTE_BUFFER, "--", argument(text), ";",
        "paste-buffer", "-p", "-d", "-b", PASTE_BUFFER, "-t", TARGET, ";",
        "run-shell", PASTE_PAUSE, ";", "send-keys", "-t", TARGET, "Enter" ]
    end

    def self.pasted?(text) = text.to_s.match?(/[\n\t]/)

    def self.typed(text)
      [ "tmux", "send-keys", "-t", TARGET, "-l", "--", argument(text), ";", "run-shell", SUBMIT_PAUSE, ";",
        "send-keys", "-t", TARGET, "Enter" ]
    end
    private_class_method :typed

    # tmux ends a command at any argument that ends in ";" and drops that ";" (tmux 3.7c),
    # so "fix it;" would arrive as "fix it". A "\;" at the end is its escape for a literal ";".
    def self.argument(text)
      text.end_with?(";") ? "#{text.delete_suffix(';')}\\;" : text
    end
    private_class_method :argument

    # Each key on its own, KEY_PAUSE apart: two Escapes sent together arrive as one
    # Alt+Escape, and OpenCode stops a turn only on a second Escape after the first.
    # @param keys [Array<String>] tmux key names, such as "Escape" or "C-c"
    def self.keys_command(keys)
      presses = keys.map { |key| [ "send-keys", "-t", TARGET, key ] }
                    .inject { |sent, press| [ *sent, ";", "run-shell", KEY_PAUSE, ";", *press ] }
      [ "tmux", *presses ]
    end

    # @return [Boolean] whether tmux accepted the keys
    def self.press(session, keys, runtime:)
      run(session, keys_command(keys), runtime: runtime)
    end

    # @return [Boolean] whether tmux accepted the keys
    def self.type(session, text, runtime:)
      run(session, command(text), runtime: runtime)
    end

    def self.run(session, cmd, runtime:)
      return false if session.container_id.blank?

      container = runtime.resolve_container(session.container_id)
      return false unless container

      Array(runtime.exec(container, cmd, timeout: EXEC_TIMEOUT))[2].to_i.zero?
    rescue StandardError => e
      Rails.logger.warn("[PaneInput] session=#{session.id} could not type into the pane: #{e.class}: #{e.message}")
      false
    end
    private_class_method :run
  end
end
