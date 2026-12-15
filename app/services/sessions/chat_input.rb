# frozen_string_literal: true

module Sessions
  # What the owner of a live chat-interface session writes in its chat, and the Stop that
  # interrupts the agent's turn. Both go to the session's Sessions::Chat::Bridge through its
  # pane (PaneInput), which takes a message only between turns; the answer comes back
  # through what the bridge records (Sessions::Chat::Reader).
  class ChatInput
    Result = Data.define(:status, :error) do
      def ok? = status.in?(%i[sent stopped])
    end

    MAX_LENGTH = 20_000

    # C0 and C1 controls but the line break and the tab: an escape in a message could end
    # the bracketed paste early and drive the bridge with what follows it.
    CONTROLS = /[\u0000-\u0008\u000B-\u001F\u007F-\u009F]/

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
        case Chat::Bridge.state(session, runtime: runtime)
        when "ready" then deliver(text)
        when "starting" then failure(:busy, "The agent is still starting. Try again in a few seconds.")
        when "working" then failure(:busy, "The agent is still working. Wait for its answer, or stop it.")
        when "exited" then failure(:closed, "The agent has stopped. Finish the session and start a new one.")
        else unreadable
        end
      end
    end

    def stop
      return closed unless open?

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

    private

    attr_reader :session

    def runtime = @runtime ||= ContainerRuntime.for_session(session)

    def open?
      session.chat_interface? && session.ready? && session.container_id.present? && session.owner_entitled?
    end

    def clean(text)
      text.to_s.encode(Encoding::UTF_8, invalid: :replace, undef: :replace, replace: "")
          .gsub(/\r\n?/, "\n").gsub(CONTROLS, "").strip
    end

    def deliver(text)
      return Result.new(status: :sent, error: nil) if PaneInput.type(session, text, runtime: runtime)

      failure(:failed, "The message did not reach the agent. Try again.")
    end

    def closed = failure(:closed, "This session no longer takes messages.")

    def unreadable = failure(:failed, "The agent could not be reached. Try again.")

    def failure(status, error) = Result.new(status: status, error: error)

    # Two sends at once (a double click, a second tab) would both find the bridge at rest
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
  end
end
