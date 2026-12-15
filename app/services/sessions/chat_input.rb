# frozen_string_literal: true

module Sessions
  # What the owner of a live session writes in its chat, typed into the agent's pane as if
  # at the terminal (PaneInput), and the Stop that interrupts the agent's turn. The answer
  # comes back through the transcript (Sessions::Chat::Reader).
  #
  # A message goes in only while the CLI rests at an empty prompt (PromptReadyDetector)
  # and its screen holds still between two reads STEADY_PAUSE apart. During a turn Codex
  # and Kiro take typed text as steering and drop the turn's work, a dialog drawn in place
  # of the input box takes it as its answer, and a draft left in the box goes out joined
  # to it. Codex streams an answer with nothing on screen to say so: only the second read
  # catches that.
  class ChatInput
    Result = Data.define(:status, :error) do
      def ok? = status.in?(%i[sent stopped])
    end

    Pane = Data.define(:state, :pastes)

    MAX_LENGTH = 20_000
    STEADY_PAUSE = "0.6"
    SCREEN_BREAK = "__aixle_screen__"

    # C0 and C1 controls but the line break and the tab: an escape in a message could end
    # the bracketed paste early and drive the TUI with what follows it.
    CONTROLS = /[\u0000-\u0008\u000B-\u001F\u007F-\u009F]/

    # A CLI's own command (`/model`, `/compact sum it up`). The CLIs keep none of them in
    # their transcript, so the chat shows the ones sent from it from TerminalSession#chat_commands.
    COMMAND = %r{\A/[a-z][\w:-]*(?:[ \t]|\z)}
    MAX_COMMANDS = 200

    def initialize(session, runtime: nil)
      @session = session
      @runtime = runtime
    end

    def say(text)
      return closed unless open?

      text = clean(text)
      return failure(:invalid, "Write a message first.") if text.empty?
      return failure(:invalid, "A message can be #{MAX_LENGTH} characters at most.") if text.length > MAX_LENGTH

      one_at_a_time do
        next bridge_say(text) if session.chat_interface?

        pane = read_pane
        case pane&.state
        when :ready then deliver(text, pane)
        when :starting then failure(:busy, "The agent is still starting. Try again in a few seconds.")
        when :working then failure(:busy, "The agent is still working. Wait for its answer, or stop it.")
        when :waiting
          failure(:busy, "The agent's terminal is waiting for something: a question, a menu or a half-typed " \
                         "message. Open the terminal to answer it.")
        else unreadable
        end
      end
    end

    def stop
      return closed unless open?
      return bridge_stop if session.chat_interface?

      keys = adapter.interrupt_keys
      return failure(:unsupported, "Stop this agent from its terminal.") if keys.blank?

      one_at_a_time do
        case read_pane&.state
        when nil then unreadable
        when :ready, :starting then failure(:idle, "The agent is not working on anything.")
        else
          next Result.new(status: :stopped, error: nil) if PaneInput.press(session, keys, runtime: runtime)

          failure(:failed, "The agent did not get the stop. Try again.")
        end
      end
    end

    private

    attr_reader :session

    def runtime = @runtime ||= ContainerRuntime.for_session(session)

    def adapter = AgentCredentialsService.for(session.agent_type).adapter

    def open?
      session.ready? && session.container_id.present? && session.owner_entitled?
    end

    def clean(text)
      text.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "")
          .gsub(/\r\n?/, "\n").gsub(CONTROLS, "").strip
    end

    # A chat-interface session's bridge says itself whether a turn runs (Chat::Bridge.state),
    # and takes a bracketed paste as one message.
    def bridge_say(text)
      case Chat::Bridge.state(session, runtime: runtime)
      when "ready" then deliver(text, Pane.new(state: :ready, pastes: true))
      when "starting" then failure(:busy, "The agent is still starting. Try again in a few seconds.")
      when "working" then failure(:busy, "The agent is still working. Wait for its answer, or stop it.")
      when "exited" then failure(:closed, "The agent has stopped. Open the terminal to see why.")
      else unreadable
      end
    end

    def bridge_stop
      one_at_a_time do
        case Chat::Bridge.state(session, runtime: runtime)
        when nil then unreadable
        when "working"
          next Result.new(status: :stopped, error: nil) if PaneInput.press(session, Chat::Bridge::STOP_KEYS, runtime: runtime)

          failure(:failed, "The agent did not get the stop. Try again.")
        else failure(:idle, "The agent is not working on anything.")
        end
      end
    end

    def deliver(text, pane)
      if PaneInput.pasted?(text) && !pane.pastes
        return failure(:invalid, "This agent takes a message on one line here. Join the lines, or paste the " \
                                 "message into its terminal.")
      end
      return failure(:failed, "The message did not reach the agent. Try again.") unless PaneInput.type(session, text, runtime: runtime)

      remember_command(text) if text.match?(COMMAND) && !session.chat_interface?
      Result.new(status: :sent, error: nil)
    end

    def remember_command(text)
      TerminalSession.where(id: session.id).where("jsonb_array_length(chat_commands) < ?", MAX_COMMANDS)
                     .update_all([ "chat_commands = chat_commands || ?::jsonb",
                                   [ { text: text, at: Time.current.iso8601(3) } ].to_json ])
    end

    def closed = failure(:closed, "This session no longer takes messages.")

    def unreadable = failure(:failed, "The agent's terminal could not be read. Try again.")

    def failure(status, error) = Result.new(status: status, error: error)

    # Two sends at once (a double click, a second tab) would both find the prompt at rest
    # and both type. The lock is held across processes and released however the block ends.
    def one_at_a_time
      connection = TerminalSession.connection
      acquired = ActiveModel::Type::Boolean.new.cast(connection.select_value(lock_sql("pg_try_advisory_lock")))
      return failure(:busy, "Another message to this agent is on its way.") unless acquired

      begin
        yield
      ensure
        connection.select_value(lock_sql("pg_advisory_unlock"))
      end
    end

    def lock_sql(function)
      ActiveRecord::Base.sanitize_sql_array([ "SELECT #{function}(hashtextextended(?, 0))", "chat_input:#{session.id}" ])
    end

    # state: :ready, :starting (the CLI is not up yet), :working (the screen moved between
    # the reads) or :waiting (it held still, but not at an empty prompt); pastes: whether
    # the CLI takes a bracketed paste. nil when the pane could not be read.
    def read_pane
      first, second, flag = screens
      return if first.nil? || second.nil?

      Pane.new(state: state(first, second), pastes: flag.to_s.strip == "1")
    end

    def state(first, second)
      case PromptReadyDetector.startup(second, agent_type: session.agent_type)
      when :queueing then return :ready
      when :launching then return :starting
      end
      return :working unless first == second

      ready = !PromptReadyDetector.measured?(session.agent_type) ||
              PromptReadyDetector.ready?(second, agent_type: session.agent_type)
      ready ? :ready : :waiting
    end

    def screens
      container = runtime.resolve_container(session.container_id)
      return [] if container.blank?

      target = PaneInput::TARGET
      capture = "tmux capture-pane -t #{target} -p -e"
      script = "#{capture} && printf '\\n#{SCREEN_BREAK}\\n' && sleep #{STEADY_PAUSE} && #{capture} && " \
               "printf '\\n#{SCREEN_BREAK}\\n' && tmux display-message -p -t #{target} '\#{bracket_paste_flag}'"
      stdout, _stderr, exit_code = runtime.exec(container, [ "/bin/sh", "-c", script ], timeout: 15)
      return [] unless exit_code.to_i.zero?

      Array(stdout).join.dup.force_encoding(Encoding::UTF_8).scrub.split("\n#{SCREEN_BREAK}\n", 3)
    rescue StandardError => e
      Rails.logger.warn("[ChatInput] session=#{session.id} could not read the pane: #{e.class}: #{e.message}")
      []
    end
  end
end
