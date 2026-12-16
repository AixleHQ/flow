# frozen_string_literal: true

module Sessions
  class Snapshot
    # The registry of what a snapshot can hold. A check names the parts it needs
    # (Sessions::Checks::Base.parts), and Sessions::Monitor reads the union of the
    # applicable checks' parts with one exec: Command builds that exec from this registry.
    #
    # Each part is one shell fragment, run in its own section of the script, so one that
    # fails (no tmux clients to list, a log not written yet) leaves the others readable.
    # A part counts as read only when its fragment exited 0.
    module Parts
      TERMINAL_LOG_PATH = "/tmp/terminal_output.log"

      # How far back the pane is captured. A CLI renders the error it stopped on at the
      # bottom (the current screen, Snapshot#screen); the scrollback above it only feeds
      # the checks that read the whole pane.
      SCROLLBACK_LINES = 1000

      # How much of a dead pane is read for what its CLI printed last.
      EXIT_OUTPUT_LINES = 200

      # How much of the raw log's end is read for the calls a redrawing CLI no longer keeps
      # in its pane (log_tail).
      LOG_TAIL_BYTES = 262_144

      ANSI_SEQUENCE = /\e\[[0-?]*[ -\/]*[@-~]|\e\][^\a\e]*(?:\a|\e\\)|\e[@-Z\\-_]/

      Part = Data.define(:name, :script, :parse)

      REGISTRY = {
        # The pane and its scrollback, rendered by tmux, without the ANSI redraw stream
        # of the raw log. The current screen comes out of it (Snapshot#screen).
        scrollback: Part.new(
          name: :scrollback,
          script: "tmux capture-pane -t agent -p -S -#{SCROLLBACK_LINES} 2>/dev/null",
          parse: ->(text) { text }
        ),
        # The end of the raw log tmux pipe-pane writes, with the ANSI escapes stripped and
        # each carriage return taken as a line break. A TUI that redraws its screen in place
        # (Kiro) keeps a finished call in the pane's history only while it is on screen; the
        # stream it sent still has the call.
        log_tail: Part.new(
          name: :log_tail,
          script: "tail -c #{LOG_TAIL_BYTES} #{TERMINAL_LOG_PATH} 2>/dev/null",
          parse: lambda do |text|
            text.to_s.gsub(ANSI_SEQUENCE, "").tr("\r", "\n")
          end
        ),
        # The pane's visible screen with its colours and attributes (`-e`). Claude Code draws
        # the placeholder of an empty input box as dim text, which only its attribute tells
        # from a draft (PromptReadyDetector).
        styled_screen: Part.new(
          name: :styled_screen,
          script: "tmux capture-pane -t agent -p -e 2>/dev/null",
          parse: ->(text) { text }
        ),
        # When the pane last sent a byte: the mtime of the log tmux pipe-pane writes
        # (docker/base/entrypoint.sh).
        log_mtime: Part.new(
          name: :log_mtime,
          script: "stat -c %Y #{TERMINAL_LOG_PATH} 2>/dev/null",
          parse: ->(text) { (epoch = text[/\d+/]) ? Time.zone.at(epoch.to_i) : nil }
        ),
        # tmux's record of each client attached to the agent pane: whether it is read-only
        # (the web terminal everyone but the session's owner gets) and when it last sent
        # input. The container's clock comes first, so a comparison does not depend on
        # clock skew.
        clients: Part.new(
          name: :clients,
          script: "date +%s && tmux list-clients -t agent -F '\#{client_readonly} \#{client_activity}' 2>/dev/null",
          parse: lambda do |text|
            clock, *rows = text.split("\n").map(&:strip).reject(&:empty?)
            Clients.new(clock: clock.to_i, rows: rows.map { |row| row.split.then { |ro, at| [ ro == "1", at.to_i ] } })
          end
        ),
        # Whether the process the agent pane runs has exited, and with what status. An
        # automatic session's CLI is that process (AgentSessionStrategy#launch_agent_in_tmux)
        # and the pane is kept once it exits (`remain-on-exit`), so tmux holds the answer.
        # Only a dead pane is captured, joined (`-J`), so a long line comes back whole.
        # A process killed by a signal has no status, only `pane_dead_signal`, so the
        # fields are split on `:` rather than on blanks.
        agent_exit: Part.new(
          name: :agent_exit,
          script: "{ d=$(tmux display-message -p -t agent '\#{pane_dead}:\#{pane_dead_status}:\#{pane_dead_signal}' 2>/dev/null) && " \
                  "echo \"$d\" && { [ \"${d%%:*}\" != 1 ] || tmux capture-pane -t agent -p -J -S -#{EXIT_OUTPUT_LINES} 2>/dev/null; }; }",
          parse: lambda do |text|
            state, *pane = text.split("\n")
            dead, status, signal = state.to_s.split(":", -1)
            AgentExit.new(dead: dead == "1", status: status.presence&.to_i, signal: signal.presence&.to_i,
                          pane: pane.join("\n"))
          end
        ),
        # A chat session's bridge state (Sessions::Chat::Bridge::Status), from the agent's
        # home, whichever user the image runs it as. Not read in a terminal session.
        bridge: Part.new(
          name: :bridge,
          script: "f=$(ls /home/*/#{Sessions::Chat::Bridge::DIR}/state.json /root/#{Sessions::Chat::Bridge::DIR}/state.json " \
                  "2>/dev/null | head -1); [ -n \"$f\" ] && cat \"$f\"",
          parse: ->(text) { Sessions::Chat::Bridge::Status.parse(text) }
        )
      }.freeze

      NAMES = REGISTRY.keys.freeze

      # `rows` are [read_only, last_input_epoch] pairs; `clock` is the container's epoch.
      Clients = Data.define(:clock, :rows) do
        # Whether a writable client sent input within `duration`.
        def input_within?(duration)
          rows.any? { |read_only, input_at| !read_only && clock - input_at < duration.to_i }
        end
      end

      # tmux's own last line on a pane it keeps ("Pane is dead (status 1, <date>)").
      PANE_DEAD_NOTICE = /\APane is dead \(/

      AgentExit = Data.define(:dead, :status, :signal, :pane) do
        def dead? = dead

        # What the CLI printed last, as one line.
        def output(rows: 12)
          Sessions::ScreenDigest.lines(pane, last: rows + 1).reject { |line| line.match?(PANE_DEAD_NOTICE) }
                                .last(rows).map(&:strip).join(" ").squeeze(" ")
        end
      end

      def self.fetch(name)
        REGISTRY.fetch(name.to_sym) { raise ArgumentError, "unknown snapshot part: #{name}" }
      end
    end
  end
end
