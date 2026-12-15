# frozen_string_literal: true

module Sessions
  module Chat
    # A session's chat interface. bridge.mjs drives the agent CLI over a protocol in the
    # session's tmux pane, in place of the CLI's own TUI: ACP for the CLIs that speak it,
    # Claude Code's stream-json, Codex's app-server (Agents::BaseAdapter#chat_command). It
    # keeps what the agent does in ~/.aixle/chat/events.jsonl (BridgeTranscript), whether it
    # is at rest in state.json, and the CLI's own id of the conversation in session-id.
    #
    # The pane stays the agent's input: Sessions::PaneInput types into the bridge as it
    # would into a TUI, and the bridge turns a submitted line or a bracketed paste into one
    # message, and Escape into a stop. What reaches a session from Flow (its chat, a page,
    # a reminder, a renewed sign-in) therefore needs no second path.
    #
    # A session gets the interface when it is created and keeps it: a restore continues it.
    # The new-session form, the API or the session's workflow step may ask for one; otherwise
    # the person's profile decides (User#session_view_for).
    module Bridge
      INTERFACES = %w[terminal chat].freeze

      # The screen key of the bridge for the screen detectors (TerminalSession#screen_kind).
      SCREEN = "aixle_chat"

      SCRIPT = File.read(File.expand_path("bridge.mjs", __dir__)).freeze

      # In /tmp, as the strategy's prompt and launch files are: a file written under a home
      # folder that does not have it yet would leave ~/.aixle to the user that wrote it.
      SCRIPT_PATH = "/tmp/.aixle-chat-bridge.mjs"
      # A pkill -f pattern for the bridge; the brackets keep it from matching the command line
      # of the shell that runs the pkill.
      PROCESS = "node /tmp/[.]aixle-chat-bridge[.]mjs"

      DIR = ".aixle/chat"
      SESSION_ID_FILE = "#{DIR}/session-id".freeze

      # The name events.jsonl is stored under: several CLIs keep a file of that name too.
      LOG_NAME = "aixle-chat.jsonl"

      STOP_KEYS = %w[Escape].freeze

      STATES = %w[starting ready working exited].freeze

      # What state.json says, as the session checks read it: the bridge's state, and the error
      # that ended the last turn or kept the conversation from starting (nil once a turn went
      # well). The error is the CLI's own words, from the protocol, never the agent's output.
      Status = Data.define(:state, :error) do
        def self.parse(text)
          data = JSON.parse(text.to_s.strip)
          new(state: STATES.include?(data["state"]) ? data["state"] : nil, error: data["error"].presence)
        rescue JSON::ParserError, TypeError, NoMethodError
          nil
        end

        def at_rest? = state == "ready"

        # The error the agent stopped on and is still waiting after.
        def stopped_on = (error if at_rest?)
      end

      module_function

      def supported?(agent_type)
        agent_type.present? && AgentCredentialsService.supported_agents.include?(agent_type.to_s) &&
          AgentCredentialsService.for(agent_type).adapter.chat_command(mode: "interactive").present?
      end

      # A session on a runner's own machine (host mode) runs the CLI outside our images,
      # where Node, which the bridge needs, may not be.
      #
      # @param requested [String, nil] "chat" or "terminal", asked for by the session's
      #   creator or its step; nil leaves it to the profile
      def interface_for(session, requested: nil)
        return session.restored_from_session.interface if session.restored_from_session
        return "terminal" unless TerminalSession::WORK_SESSION_TYPES.include?(session.session_type)
        return "terminal" unless supported?(session.agent_type)
        return "terminal" if session.runner_id.present? && Runners::Interface.session_on_host?(session)
        return requested if INTERFACES.include?(requested)

        membership = session.user&.company_memberships&.find_by(company_id: session.company_id)
        session.user&.session_view_for(membership) == "chat" ? "chat" : "terminal"
      end

      def events_path(adapter) = "#{adapter.home_dir}/#{DIR}/events.jsonl"

      def state_path(adapter) = "#{adapter.home_dir}/#{DIR}/state.json"

      # @param prompt_path [String, nil] a file whose text the bridge sends as the first message
      # @param resume_id [String, nil] the CLI's id of a conversation to go on with
      def launch_command(adapter, mode:, model:, effort:, prompt_path: nil, resume_id: nil)
        chat = adapter.chat_command(mode: mode, model: model, effort: effort, resume: resume_id)
        flags = { "--dialect" => chat.dialect, "--model" => chat.model, "--effort" => chat.effort,
                  "--prompt-file" => prompt_path, "--resume" => resume_id }.compact_blank
        [ chat.env, "node", SCRIPT_PATH,
          *flags.flat_map { |flag, value| [ flag, Shellwords.escape(value) ] }, "--", chat.command ].compact_blank.join(" ")
      end

      # What the bridge says it is doing: "starting", "ready", "working" or "exited"; nil when
      # its state could not be read.
      def state(session, runtime:)
        container = runtime.resolve_container(session.container_id)
        return if container.blank?

        adapter = AgentCredentialsService.for(session.agent_type).adapter
        stdout, _stderr, exit_code = runtime.exec(container, [ "cat", state_path(adapter) ], timeout: 15)
        return unless exit_code.to_i.zero?

        value = JSON.parse(Array(stdout).join)["state"]
        value if STATES.include?(value)
      rescue JSON::ParserError, TypeError
        nil
      rescue StandardError => e
        Rails.logger.warn("[Chat::Bridge] session=#{session.id} could not read the bridge's state: #{e.class}: #{e.message}")
        nil
      end
    end
  end
end
