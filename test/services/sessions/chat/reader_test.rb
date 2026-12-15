# frozen_string_literal: true

require "test_helper"
require "down/chunked_io"

module Sessions
  module Chat
    class ReaderTest < ActiveSupport::TestCase
      PATH = "/home/claude/.claude/projects/-workspace/abc.jsonl"
      OTHER = "/home/claude/.claude/projects/-workspace/def.jsonl"

      setup do
        @runtime = stub_container_runtime
        @runtime.run_exec_in_shell(Reader::FILE_MARKER)
        @user = create(:user, :with_company)
      end

      teardown { cleanup_runtime_overrides }

      def said(text, uuid: SecureRandom.uuid)
        { type: "user", uuid: uuid, timestamp: "2026-12-14T10:00:00Z", message: { role: "user", content: text } }.to_json + "\n"
      end

      def called(id)
        { type: "assistant", uuid: SecureRandom.uuid, timestamp: "2026-12-14T10:00:01Z",
          message: { id: "m1", content: [ { type: "tool_use", id: id, name: "Bash", input: { command: "ls" } } ] } }.to_json + "\n"
      end

      def answered(id)
        { type: "user", uuid: SecureRandom.uuid, timestamp: "2026-12-14T10:00:02Z",
          message: { content: [ { type: "tool_result", tool_use_id: id, content: "a.md" } ] } }.to_json + "\n"
      end

      def bookkeeping = { type: "file-history-snapshot", messageId: "x" }.to_json + "\n"

      def running_session(agent_type = "claude_code")
        create(:terminal_session, :agent_session, :running, user: @user, agent_type: agent_type)
      end

      test "a first read takes the conversation of every file in one exec, file after file, up to the last whole line" do
        done = bookkeeping + said("first") + called("t1")
        @runtime.fs[PATH] = done + said("half")[0, 30]
        @runtime.fs[OTHER] = said("second")

        result = Reader.new(running_session).call

        assert_equal [ :ok, true, true ], [ result.status, result.live, result.reset ]
        assert_equal [ "first", nil, "second" ], result.entries.map { |e| e[:text] }
        assert_equal({ PATH => done.bytesize, OTHER => said("second").bytesize }, Reader.decode(result.cursor))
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

      test "a later read that meets a rewind reads the whole transcript again" do
        path = "/home/gemini/.gemini/tmp/workspace/chats/session-1.jsonl"
        line = ->(record) { record.to_json + "\n" }
        @runtime.fs[path] = line.({ id: "u1", type: "user", content: "First" }) + line.({ id: "u2", type: "user", content: "Second" })
        session = running_session("gemini_cli")
        first = Reader.new(session).call

        @runtime.fs[path] += line.({ "$rewindTo" => "u2" }) + line.({ id: "u3", type: "user", content: "Instead" })
        result = Reader.new(session, cursor: first.cursor).call

        assert result.reset
        assert_equal %w[First Instead], result.entries.map { |e| e[:text] }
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

      test "every read carries the CLI's own commands sent from the chat, which the transcript never has" do
        session = running_session
        session.update!(chat_commands: [ { "text" => "/model", "at" => "2026-12-14T10:00:05.000Z" } ])
        @runtime.fs[PATH] = said("first")
        first = Reader.new(session).call
        later = Reader.new(session, cursor: first.cursor).call

        command = { id: "command-0", text: "/model", at: "2026-12-14T10:00:05.000Z" }
        assert_equal [ command ], first.commands
        assert_empty later.entries
        assert_equal [ command ], later.commands
      end

      test "a running session whose container is gone is unavailable" do
        @runtime.unreachable_on_exec(Reader::FILE_MARKER)

        result = Reader.new(running_session).call

        assert_equal [ :unavailable, false ], [ result.status, result.reset ]
      end

      test "reads only the newest transcript files, as many as a cursor can name" do
        (Reader::MAX_FILES + 1).times { |i| @runtime.fs[PATH.sub("abc", format("f%02d", i))] = said("message #{i}") }

        result = Reader.new(running_session).call

        assert_equal Reader::MAX_FILES, Reader.decode(result.cursor).size
        assert_equal Reader::MAX_FILES, result.entries.size
      end

      test "reads a finished session's stored transcript, whole, and leaves its other logs alone" do
        session = create(:terminal_session, :agent_session, user: @user, state: "finished")
        store(session, "3f1c.jsonl", bookkeeping + called("t1") + answered("t1"))
        store(session, "terminal_output.log", "\e[31mraw\e[0m")

        result = Reader.new(session, cursor: Reader.encode(PATH => 5)).call

        assert_equal [ :ok, false, true, nil ], [ result.status, result.live, result.reset, result.cursor ]
        assert_equal [ [ "tool", "done" ] ], result.entries.map { |e| e.values_at(:type, :status) }
      end

      test "a finished session's transcript is read from object storage, which hands its file out in chunks" do
        original = SessionLogUploader.storages[:store]
        SessionLogUploader.storages[:store] = ChunkedStorage.new
        session = create(:terminal_session, :agent_session, user: @user, state: "finished")
        store(session, "3f1c.jsonl", bookkeeping + called("t1") + answered("t1"))

        assert_equal [ [ "tool", "done" ] ], Reader.new(session).call.entries.map { |e| e.values_at(:type, :status) }
      ensure
        SessionLogUploader.storages[:store] = original
      end

      test "a finished session with no stored transcript is unavailable" do
        session = create(:terminal_session, :agent_session, user: @user, state: "finished")

        assert_equal :unavailable, Reader.new(session).call.status
      end

      test "a session no agent ran in is unsupported" do
        session = create(:terminal_session, :running, user: @user, session_type: "tool_setup", agent_type: nil)

        assert_equal :unsupported, Reader.new(session).call.status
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
