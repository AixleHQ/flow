# frozen_string_literal: true

require "test_helper"
require "open3"

module Agents
  # docker/opencode/aixle-opencode-sync.py appends OpenCode's conversation, which lives in its
  # SQLite database, to the JSONL file the session page reads (Sessions::Chat::OpencodeTranscript).
  # It runs in the container, so it is exercised as the python3 script it is, against a
  # database with the columns it reads.
  class OpencodeChatExportTest < ActiveSupport::TestCase
    SYNC = Rails.root.join("docker/opencode/aixle-opencode-sync.py").to_s

    SCHEMA = <<~SQL
      CREATE TABLE session_v2 (id text PRIMARY KEY, parent_id text);
      CREATE TABLE session_message (id text PRIMARY KEY, session_id text, type text, seq integer, time_updated integer, data text);
      CREATE TABLE session_part (message_id text, session_id text, ordinal integer, type text, time_updated integer, data text);
      CREATE TABLE credential (id text PRIMARY KEY, value text NOT NULL);
      INSERT INTO session_v2 VALUES ('ses_main', NULL), ('ses_helper', 'ses_main');
      INSERT INTO credential VALUES ('cred_1', '{"type":"key","key":"sk-test-secret"}');
    SQL

    setup do
      @dir = Dir.mktmpdir("opencode-chat")
      @db = File.join(@dir, "opencode.db")
      @out = File.join(@dir, "chat.jsonl")
      sql(SCHEMA)
    end

    teardown { FileUtils.remove_entry(@dir) }

    test "appends each message and part of the top-level session, again only when it changes, and nothing else" do
      sql(<<~SQL)
        INSERT INTO session_message VALUES ('m1', 'ses_main', 'user', 1, 10, '{"text":"Fix count.py"}');
        INSERT INTO session_message VALUES ('m2', 'ses_main', 'assistant', 2, 11, '{"content":[]}');
        INSERT INTO session_part VALUES ('m2', 'ses_main', 0, 'text', 11, '{"type":"text","text":"Look"}');
        INSERT INTO session_message VALUES ('h1', 'ses_helper', 'user', 1, 12, '{"text":"helper prompt"}');
      SQL
      export
      export

      assert_equal [ %w[message m1], %w[message m2], [ "part", "Look" ] ], lines.map { |l| summary(l) }

      sql("UPDATE session_part SET data = '{\"type\":\"text\",\"text\":\"Looking\"}', time_updated = 13")
      export

      assert_equal [ "part", "Looking" ], summary(lines.last)
      assert_equal 4, lines.size
      assert_no_match(/sk-test-secret|helper prompt/, File.read(@out))
      assert_equal "600", format("%o", File.stat(@out).mode & 0o777)
    end

    test "a row that is not JSON does not hold back the rows after it" do
      sql(<<~SQL)
        INSERT INTO session_message VALUES ('m1', 'ses_main', 'user', 1, 10, 'not json');
        INSERT INTO session_message VALUES ('m2', 'ses_main', 'user', 2, 11, '{"text":"Next"}');
      SQL
      export

      assert_equal [ [ "m1", {} ], [ "m2", { "text" => "Next" } ] ], lines.map { |l| [ l["message"]["id"], l["message"]["data"] ] }
    end

    private

    def sql(text)
      _out, err, status = Open3.capture3("python3", "-I", "-c", "import sqlite3, sys; c = sqlite3.connect(sys.argv[1]); c.executescript(sys.argv[2]); c.commit()", @db, text)
      assert status.success?, err
    end

    # Each call is a new process, as a restarted sync would be.
    def export
      script = "import importlib.util, sys; spec = importlib.util.spec_from_file_location('sync', sys.argv[1]); " \
               "sync = importlib.util.module_from_spec(spec); spec.loader.exec_module(sync); sync.Chat(sys.argv[3]).append(sys.argv[2])"
      _out, err, status = Open3.capture3("python3", "-I", "-c", script, SYNC, @db, @out)
      assert status.success?, err
    end

    def lines = File.readlines(@out).map { |line| JSON.parse(line) }

    def summary(line)
      line["message"] ? [ "message", line["message"]["id"] ] : [ "part", line.dig("part", "data", "text") ]
    end
  end
end
