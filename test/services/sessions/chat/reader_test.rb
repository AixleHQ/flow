# frozen_string_literal: true

require "test_helper"
require "down/chunked_io"

module Sessions
  module Chat
    class ReaderTest < ActiveSupport::TestCase
      PATH = "/home/claude/.aixle/chat/events.jsonl"

      setup do
        @runtime = stub_container_runtime
        @runtime.run_exec_in_shell(Reader::FILE_MARKER)
        @user = create(:user, :with_company)
      end

      teardown { cleanup_runtime_overrides }

      def event(update) = { at: "2026-12-14T10:00:00.000Z", update: update }.to_json + "\n"

      def said(text) = event({ sessionUpdate: "user_message_chunk", content: { type: "text", text: text } })

      def called(id)
        event({ sessionUpdate: "tool_call", toolCallId: id, title: "ls", kind: "execute", status: "in_progress",
                rawInput: { command: "ls" } })
      end

      def answered(id)
        event({ sessionUpdate: "tool_call_update", toolCallId: id, status: "completed",
                content: [ { type: "content", content: { type: "text", text: "a.md" } } ] })
      end

      def bookkeeping = event({ sessionUpdate: "usage", input: 10 })

      def running_session
        create(:terminal_session, :agent_session, :running, user: @user, agent_type: "claude_code", interface: "chat")
      end

      test "a first read takes the conversation in one exec, up to the last whole line" do
        done = bookkeeping + said("first") + called("t1")
        @runtime.fs[PATH] = done + said("half")[0, 30]

        result = Reader.new(running_session).call

        assert_equal [ :ok, true, true ], [ result.status, result.live, result.reset ]
        assert_equal [ "first" ], result.entries.filter_map { |e| e[:text] }
        assert_equal [ "tool" ], result.entries.drop(1).map { |e| e[:type] }
        assert_equal({ PATH => done.bytesize }, Reader.decode(result.cursor))
        assert_equal 1, @runtime.execs.size
      end

      test "a later read takes only what was appended, and finishes the calls an earlier read returned" do
        session = running_session
        @runtime.fs[PATH] = said("first") + called("t1")
        first = Reader.new(session).call

        half = said("half")
        @runtime.fs[PATH] += answered("t1") + said("next") + half[0, 30]
        later = Reader.new(session, cursor: first.cursor).call

        assert_not later.reset
        assert_equal [ "next" ], later.entries.map { |e| e[:text] }
        assert_equal [ { id: "t1", status: "done", output: "a.md" } ], later.updates
        assert_includes @runtime.execs.last.join(" "), "'#{PATH}') off=#{Reader.decode(first.cursor)[PATH]} ;;"

        @runtime.fs[PATH] += half[30..]
        assert_equal [ "half" ], Reader.new(session, cursor: later.cursor).call.entries.map { |e| e[:text] }
      end

      def listed(*names) = event({ sessionUpdate: "available_commands_update", availableCommands: names.map { |n| { name: n } } })

      test "a first read brings the commands the CLI listed when it started, though the newest part of a long chat is all it keeps" do
        session = running_session
        @runtime.fs[PATH] = listed("compact", "review") + said("x" * 300) + said("latest")

        first = Reader.new(session, max_bytes: 200).call

        assert_equal %w[compact review], first.commands.pluck(:name)
        assert_equal [ "latest" ], first.entries.map { |e| e[:text] }

        @runtime.fs[PATH] += said("next")
        assert_nil Reader.new(session, cursor: first.cursor).call.commands
        @runtime.fs[PATH] += listed("compact")
        assert_equal %w[compact], Reader.new(session, cursor: first.cursor).call.commands.pluck(:name)
      end

      test "a finished session's stored chat brings its commands too" do
        session = create(:terminal_session, :agent_session, user: @user, state: "finished", interface: "chat")
        store(session, Bridge::LOG_NAME, listed("init") + said("x" * 300) + said("latest"))

        result = Reader.new(session, max_bytes: 200).call

        assert_equal [ %w[init], [ "latest" ] ], [ result.commands.pluck(:name), result.entries.map { |e| e[:text] } ]
      end

      test "a cursor naming anything but a transcript path is dropped before it reaches the shell" do
        @runtime.fs[PATH] = said("x")
        cursor = Reader.encode("/etc/passwd" => 1, "#{PATH}'; rm -rf /; '" => 2, PATH => "9")

        result = Reader.new(running_session, cursor: cursor).call

        script = @runtime.execs.last.join(" ")
        assert_not_includes script, "/etc/passwd"
        assert_not_includes script, "rm -rf"
        assert_not_includes script, "off=9"
        assert result.reset
      end

      test "a live read that fails keeps what the chat holds and its place" do
        session = running_session
        @runtime.fs[PATH] = said("first")
        first = Reader.new(session).call

        @runtime.answer_exec(Reader::FILE_MARKER, exit_code: 1)
        failed = Reader.new(session, cursor: first.cursor).call

        assert_equal [ :unavailable, false, first.cursor ], [ failed.status, failed.reset, failed.cursor ]
        assert_empty failed.entries
      end

      test "a running session whose container is gone is unavailable" do
        @runtime.unreachable_on_exec(Reader::FILE_MARKER)

        result = Reader.new(running_session).call

        assert_equal [ :unavailable, false ], [ result.status, result.reset ]
      end

      test "reads a finished session's stored transcript, whole, and leaves its other logs alone" do
        session = create(:terminal_session, :agent_session, user: @user, state: "finished", interface: "chat")
        store(session, Bridge::LOG_NAME, bookkeeping + called("t1") + answered("t1"))
        store(session, "terminal_output.log", "\e[31mraw\e[0m")

        result = Reader.new(session, cursor: Reader.encode(PATH => 5)).call

        assert_equal [ :ok, false, true, nil ], [ result.status, result.live, result.reset, result.cursor ]
        assert_equal [ [ "tool", "done" ] ], result.entries.map { |e| e.values_at(:type, :status) }
      end

      test "a finished session's transcript is read from object storage, which hands its file out in chunks" do
        original = SessionLogUploader.storages[:store]
        SessionLogUploader.storages[:store] = ChunkedStorage.new
        session = create(:terminal_session, :agent_session, user: @user, state: "finished", interface: "chat")
        store(session, Bridge::LOG_NAME, bookkeeping + called("t1") + answered("t1"))

        assert_equal [ [ "tool", "done" ] ], Reader.new(session).call.entries.map { |e| e.values_at(:type, :status) }
      ensure
        SessionLogUploader.storages[:store] = original
      end

      test "a finished session with no stored transcript is unavailable" do
        session = create(:terminal_session, :agent_session, user: @user, state: "finished", interface: "chat")

        assert_equal :unavailable, Reader.new(session).call.status
      end

      test "a session that runs its CLI's own terminal has no chat" do
        session = create(:terminal_session, :agent_session, :running, user: @user, agent_type: "claude_code",
                                                                       interface: "terminal")

        assert_equal :unsupported, Reader.new(session).call.status
        assert_empty @runtime.execs
      end

      private

      # S3 opens a stored file as a Down::ChunkedIO, which reads by the chunk and has no #each_line.
      class ChunkedStorage < Shrine::Storage::Memory
        def open(id, **)
          data = super.read
          Down::ChunkedIO.new(chunks: data.scan(/.{1,7}/m).each, size: data.bytesize)
        end
      end

      def store(session, name, body)
        io = StringIO.new(body)
        io.define_singleton_method(:original_filename) { name }
        SessionLog.create!(terminal_session: session, name: name, file: io, file_size: body.bytesize,
                           content_type: "text/plain; charset=utf-8")
      end
    end
  end
end
