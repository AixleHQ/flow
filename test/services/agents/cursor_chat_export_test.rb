# frozen_string_literal: true

require "test_helper"
require "open3"

module Agents
  # docker/cursor-cli/aixle-cursor-chat.py writes the chats Cursor keeps in SQLite stores of
  # content-addressed blobs to the JSONL files Sessions::Chat::CursorTranscript reads. It runs
  # in the container, so it is exercised as the python3 script it is, against a store laid out
  # as Cursor lays one out.
  class CursorChatExportTest < ActiveSupport::TestCase
    EXPORT = Rails.root.join("docker/cursor-cli/aixle-cursor-chat.py").to_s
    CHAT = "0b1c2d3e-0000-4000-8000-000000000001"

    setup do
      @home = Dir.mktmpdir("cursor-chat")
      @db = File.join(@home, ".cursor/chats/ws/#{CHAT}/store.db")
      FileUtils.mkdir_p(File.dirname(@db))
      @out = File.join(@home, ".aixle/cursor-chat/#{CHAT}.jsonl")
    end

    teardown { FileUtils.remove_entry(@home) }

    test "appends the messages the root lists, in order and only once, without the system prompt or the store's key" do
      store([ system, said("Fix count.py"), replied("Done.") ])
      export
      export

      assert_equal [ [ 1, "user" ], [ 2, "assistant" ] ], lines.map { |l| [ l["index"], l.dig("message", "role") ] }
      assert_no_match(/blob-key-value|providerOptions|experimental_content/, File.read(@out))

      store([ system, said("Fix count.py"), replied("Done."), said("Thanks") ])
      export

      assert_equal [ 1, 2, 3 ], lines.map { |l| l["index"] }
      assert_equal "600", format("%o", File.stat(@out).mode & 0o777)
    end

    test "a chat that starts its list again is rewound to where it parts from what was written" do
      store([ system, said("Fix count.py"), replied("Done.") ])
      export
      store([ system, said("<summary_content>Fixed it.</summary_content>") ])
      export

      assert_equal [ { "chat" => CHAT, "rewind" => 1 }, 1 ], lines.last(2).map { |l| l.key?("rewind") ? l : l["index"] }
    end

    private

    def system = { role: "system", content: "You are Cursor." }
    def said(text) = { role: "user", content: [ { type: "text", text: "<user_query>#{text}</user_query>" } ], providerOptions: { x: 1 } }
    def replied(text) = { role: "assistant", id: "1", content: [ { type: "text", text: text, experimental_content: [ { type: "text", text: text } ] } ] }

    # The root lists each message's hash as field 1 (wire type 2, 32 bytes); field 8 is
    # something else Cursor keeps there, which the exporter must step over.
    def store(messages)
      blobs = messages.to_h { |m| (json = m.to_json; [ Digest::SHA256.hexdigest(json), json ]) }
      root = blobs.keys.map { |hash| "\x0a\x20".b + [ hash ].pack("H*") }.join + "\x42\x02ok".b
      root_id = Digest::SHA256.hexdigest(root)
      meta = { agentId: CHAT, latestRootBlobId: root_id, blobEncryptionKey: "blob-key-value", name: "Probe" }.to_json.unpack1("H*")
      script = <<~PY
        import sqlite3, sys, json
        db = sqlite3.connect(sys.argv[1])
        db.executescript("CREATE TABLE IF NOT EXISTS blobs (id TEXT PRIMARY KEY, data BLOB); CREATE TABLE IF NOT EXISTS meta (key TEXT PRIMARY KEY, value TEXT)")
        for blob_id, hex_data in json.loads(sys.argv[2]).items():
            db.execute("INSERT OR REPLACE INTO blobs VALUES (?, ?)", (blob_id, bytes.fromhex(hex_data)))
        db.execute("INSERT OR REPLACE INTO meta VALUES ('0', ?)", (sys.argv[3],))
        db.commit()
      PY
      rows = blobs.transform_values { |json| json.unpack1("H*") }.merge(root_id => root.unpack1("H*"))
      _out, err, status = Open3.capture3("python3", "-I", "-c", script, @db, rows.to_json, meta)
      assert status.success?, err
    end

    def export
      _out, err, status = Open3.capture3("python3", "-I", EXPORT, "--home", @home)
      assert status.success?, err
      assert_empty err
    end

    def lines = File.readlines(@out).map { |line| JSON.parse(line) }
  end
end
