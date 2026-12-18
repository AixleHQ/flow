# frozen_string_literal: true

require "test_helper"

module Sessions
  class LogCollectorTest < ActiveSupport::TestCase
    include SecretLeakAssertions

    CLAUDE_TRANSCRIPT = "/home/claude/.claude/projects/-workspace/9d000c89.jsonl"

    setup do
      @runtime = stub_container_runtime
      @company = create(:company)
      @user = create(:user, :admin, company: @company)
      @project = create(:project, company: @company, owner: @user)
      @session = create(:terminal_session, :agent_session, :running, user: @user, project: @project)
      @adapter = Agents::ClaudeCodeAdapter.new
      @container = @runtime.resolve_container(@session.container_id.presence || "abc123")
      @runtime.fs["/var/log/context.log"] = "injected context\n"
      @runtime.fs["/var/log/mitm/http.log"] = "POST /v1/messages\n"
      @runtime.fs[CLAUDE_TRANSCRIPT] = %({"type":"assistant"}\n)
    end

    teardown do
      cleanup_runtime_overrides
      SessionLogUploader.storages.delete(PRESIGNED_KEY) if @registered_presigned_key
    end

    def collect(max_bytes: Sessions::LogCollector::DEFAULT_MAX_BYTES, cache_storage_key: :cache)
      LogCollector.new(
        session: @session,
        container: @container,
        adapter: @adapter,
        runtime: @runtime,
        redactor: SecretRedactor.for_session(@session),
        max_bytes: max_bytes,
        cache_storage_key: cache_storage_key
      ).call
    end

    test "collects the agent's own transcript through the declared glob" do
      result = collect

      assert_empty result.failures
      log = @session.session_logs.find_by(name: "9d000c89.jsonl")
      assert_not_nil log, "the transcript matched by the glob was not collected"
      assert_equal %({"type":"assistant"}\n), log.file.read
      assert_equal %({"type":"assistant"}\n), result.contents["logs/9d000c89.jsonl"]
    end

    test "keeps a chat-interface session's conversation under the bridge's own name" do
      @session.update!(interface: "chat")
      @runtime.fs["/home/claude/.aixle/chat/events.jsonl"] = %({"update":{"sessionUpdate":"turn_end"}}\n)

      collect

      assert_equal %({"update":{"sessionUpdate":"turn_end"}}\n), @session.session_logs.find_by!(name: Chat::Bridge::LOG_NAME).file.read
      assert @session.session_logs.exists?(name: "9d000c89.jsonl")
    end

    test "reads a bounded tail instead of copying the whole file" do
      @runtime.fs["/var/log/mitm/http.log"] = "old bytes" + ("x" * 100) + "the tail"

      collect(max_bytes: 8)

      command = @runtime.execs.find { |c| c.join(" ").include?("tail -c") }.join(" ")
      assert_match(/tail -c 8 /, command)
      assert_equal "the tail", @session.session_logs.find_by(name: "http.log").file.read
    end

    test "says in a report when a log was too large to collect whole" do
      @runtime.fs["/var/log/mitm/http.log"] = "y" * 50

      result = collect(max_bytes: 8)

      assert_includes result.failures.join, "/var/log/mitm/http.log — truncated: kept the last 8 of 50 bytes"
      report = @session.session_logs.find_by(name: LogCollector::REPORT_NAME)
      assert_not_nil report, "a truncated log left no trace of having been truncated"
      assert_includes report.file.read, "truncated"
    end

    test "says in its report when a read came back cut, from the size its listing gave" do
      @runtime.fs["/var/log/mitm/http.log"] = "z" * 50
      # FakeRuntime answers `tail` whole; a runner's output cap is simulated by cutting it.
      @runtime.extend(Module.new do
        def exec(id, cmd, opts = {})
          stdout, stderr, code = super
          cmd.join(" ").include?("tail -c") ? [ [ stdout.join.first(10) ], stderr, code ] : [ stdout, stderr, code ]
        end
      end)

      result = collect

      assert_includes result.failures.join, "/var/log/mitm/http.log — cut: 10 of 50 bytes came back from the container"
      assert_includes @session.session_logs.find_by!(name: LogCollector::REPORT_NAME).file.read, "cut: 10 of 50"
    end

    test "reports a declared path the container does not have" do
      @runtime.fs.delete("/var/log/context.log")

      result = collect

      assert_includes result.failures.join, "/var/log/context.log — declared, but no such file"
    end

    test "stays silent about a glob that matches nothing" do
      @runtime.fs.delete("/home/claude/.claude/projects/-workspace/9d000c89.jsonl")

      result = collect

      assert_empty result.failures
      assert_nil @session.session_logs.find_by(name: LogCollector::REPORT_NAME)
    end

    test "reports a read failure rather than dropping the log silently" do
      @runtime.fail_read("/var/log/context.log")

      result = collect

      assert_includes result.failures.join, "/var/log/context.log — read failed"
      assert_nil @session.session_logs.find_by(name: "context.log")
      assert_not_nil @session.session_logs.find_by(name: LogCollector::REPORT_NAME)
    end

    test "redacts a session secret before the bytes are persisted" do
      item = create(:config_item, :secret, scope: @project, name: "API_TOKEN", value: "s3cr3t-value")
      @session.config_items << item
      @runtime.fs["/var/log/context.log"] = "called with s3cr3t-value\n"

      collect

      stored = @session.session_logs.find_by(name: "context.log").file.read
      assert_not_includes stored, "s3cr3t-value"
    end

    test "an empty log is neither persisted nor reported" do
      @runtime.fs["/var/log/context.log"] = ""

      result = collect

      assert_empty result.failures
      assert_nil @session.session_logs.find_by(name: "context.log")
    end

    # --- the container uploads its own logs ---
    #
    # The cap only ever existed because redaction ran in this process, which forced every
    # byte through it. Once the container scrubs its own logs the transfer is none of our
    # business, so these assert on who moves the bytes rather than on how many.

    # A cache storage that can sign a PUT, plus the other end of that PUT: the fake
    # container runtime records the transfer and this puts the bytes where the signed URL
    # said they would land, so the attachment that follows is a real one.
    PRESIGNED_KEY = :log_collector_test_cache

    # A cache storage that can sign a PUT, plus the other end of that PUT: the fake
    # container runtime records the transfer and this puts the bytes where the signed URL
    # said they would land, so the attachment that follows is a real one. Registered under
    # its own key rather than over :cache, because the signed URL and the attachment must
    # name the same storage and nothing else in the suite should see this one.
    def presigned_cache
      storage = Shrine::Storage::Memory.new
      def storage.presign(id, **) = { url: "https://storage.test/cache/#{id}" }

      # On the uploader's registry, which is the one the attachment resolves against — a
      # Shrine subclass copies the storages hash when it is defined, so registering on
      # Shrine alone is invisible here (and passes in isolation only because the subclass
      # had not been autoloaded yet).
      SessionLogUploader.storages[PRESIGNED_KEY] = storage
      @registered_presigned_key = true
      @runtime.on_upload { |_path, url, content| storage.upload(StringIO.new(content), url.split("/").last) }
      PRESIGNED_KEY
    end

    def with_filters
      @runtime.fs[LogCollector::FILTER_MARKER_PATH] = "# filters\n"
      yield
    end

    # What get_config_item does before it answers: record the access, then publish the
    # value into the container's redaction list.
    def hand_out(value)
      item = create(:config_item, :secret, scope: @project, name: "PROJECT_X_API_KEY", value: value)
      @session.config_items << item
      ConfigItemAccess.record!(config_item: item, session: @session, user: @user)
      assert SecretRegistry.publish!(@session, runtime: @runtime, container: @container)
    end

    def uploaded_paths = @runtime.uploads.map { |u| u[:path] }

    test "has the container upload every log itself, masking the ones its filters did not write" do
      with_filters { collect(max_bytes: 8, cache_storage_key: presigned_cache) }

      assert_includes uploaded_paths, "/var/log/mitm/http.log"
      assert_not_includes uploaded_paths, CLAUDE_TRANSCRIPT, "a log no filter wrote left the container unmasked"
      assert(uploaded_paths.any? { |path| path.start_with?("/tmp/.aixle-masked-") && path.end_with?(".jsonl") })
      assert_empty @runtime.execs.select { |c| c.join(" ").include?("tail -c") },
                   "a log the container uploaded was also read through this process"
      assert_equal %({"type":"assistant"}\n), @session.session_logs.find_by(name: "9d000c89.jsonl").file.read
      assert_not(@runtime.fs.keys.any? { |path| path.start_with?("/tmp/.aixle-masked-") }, "a masked copy was left behind")
    end

    # Claude Code writes its transcript itself, so no write-time filter ever saw it, and
    # it reached storage verbatim because nothing had declared it.
    test "masks the Claude transcript inside the container before it is uploaded" do
      @runtime.fs[CLAUDE_TRANSCRIPT] = recording("claude_code_2.1.310_transcript.jsonl")
      hand_out(RECORDED_SECRET)

      with_filters { collect(cache_storage_key: presigned_cache) }

      log = @session.session_logs.find_by(name: "9d000c89.jsonl")
      stored = log.file.read
      assert_no_secret stored
      assert_equal stored.bytesize, log.file_size
      stored.each_line { |line| JSON.parse(line) }
    end

    test "keeps the whole log — an uploaded one is never truncated" do
      big = "x" * 5_000
      @runtime.fs["/var/log/mitm/http.log"] = big

      with_filters { collect(max_bytes: 8, cache_storage_key: presigned_cache) }

      log = @session.session_logs.find_by(name: "http.log")
      assert_equal big.bytesize, log.file_size
      assert_equal big, log.file.read
      assert_empty @session.session_logs.where(name: LogCollector::REPORT_NAME)
    end

    test "keeps the bounded read for a container built before the filters shipped" do
      collect(cache_storage_key: presigned_cache)

      assert_empty @runtime.uploads
      assert_not_nil @session.session_logs.find_by(name: "context.log")
    end

    test "hands an uploaded log back as a stream rather than a String" do
      @runtime.fs["/var/log/mitm/http.log"] = "{\"direction\":\"response\"}\n" * 3

      result = with_filters { collect(cache_storage_key: presigned_cache) }

      source = result.contents["logs/http.log"]
      assert_kind_of LogSource, source
      assert_equal 3, source.each_line.count
    end

    # A log an adapter parses for usage takes the same direct path as every other: the
    # transfer out of the container is what used to fail, not the parsing.
    test "uploads the log an adapter parses for usage like any other" do
      @adapter = Agents::CursorCliAdapter.new
      @runtime.fs["/var/log/mitm/http.log"] = "POST /v1/messages\n"

      with_filters { collect(cache_storage_key: presigned_cache) }

      assert_includes @runtime.uploads.map { |u| u[:path] }, "/var/log/mitm/http.log"
    end

    # --- logs the agent CLI writes itself ---
    #
    # Kiro's transcript holds every tool result verbatim, a get_config_item answer
    # included, and no write-time filter ever sees it.

    KIRO_TRANSCRIPT = "/home/kiro/.kiro/sessions/c52ddf65/sess_3fdd2276/messages.jsonl"
    KIRO_SUB_TRANSCRIPT = "/home/kiro/.kiro/sessions/c52ddf65/sess_3fdd2276/sub-executions/0b7e5c1a.jsonl"
    KIRO_SERVER_LOG = "/home/kiro/.kiro/logs/20261028T135607984/kiro.log"

    def use_kiro_adapter
      @adapter = Agents::KiroCliAdapter.new
      @runtime.fs[KIRO_TRANSCRIPT] =
        %({"payload":{"type":"tool_result","content":"Caught error reading: ENOENT","success":false}}\n)
      @runtime.fs[KIRO_SUB_TRANSCRIPT] =
        %({"payload":{"type":"tool_result","content":"browser_click: element not found","success":false}}\n)
      @runtime.fs[KIRO_SERVER_LOG] = %({"level":"error","message":"[read_file] Failed to read file"}\n)
    end

    test "collects Kiro's transcripts and server log, failing tool results included" do
      use_kiro_adapter

      result = collect

      assert_empty result.failures
      assert_includes @session.session_logs.find_by(name: "sess_3fdd2276.messages.jsonl").file.read,
                      %("content":"Caught error reading: ENOENT","success":false)
      assert_includes @session.session_logs.find_by(name: "sess_3fdd2276.sub-0b7e5c1a.jsonl").file.read,
                      %("content":"browser_click: element not found","success":false)
      assert_includes @session.session_logs.find_by(name: "20261028T135607984-kiro.log").file.read,
                      "Failed to read file"
      assert_includes result.contents.keys, "logs/sess_3fdd2276.messages.jsonl"
      assert_includes result.contents.keys, "logs/http.log", "a usage log lost the key its parser reads"
    end

    # Two conversations in one container (an agent restart, a /clear) used to make two
    # rows both named messages.jsonl, and contents kept only the last one.
    test "stores two Kiro conversations under distinct names" do
      use_kiro_adapter
      @runtime.fs["/home/kiro/.kiro/sessions/c52ddf65/sess_77aa0011/messages.jsonl"] = %({"payload":{}}\n)

      result = collect

      names = @session.session_logs.pluck(:name)
      assert_includes names, "sess_3fdd2276.messages.jsonl"
      assert_includes names, "sess_77aa0011.messages.jsonl"
      assert_equal names.uniq, names
      assert_includes result.contents.keys, "logs/sess_77aa0011.messages.jsonl"
    end

    test "masks the logs Kiro writes itself inside the container before uploading them" do
      use_kiro_adapter
      hand_out("s3cr3t-value")
      @runtime.fs[KIRO_TRANSCRIPT] = %({"payload":{"type":"tool_result","content":"s3cr3t-value"}}\n)
      @runtime.fs[KIRO_SUB_TRANSCRIPT] = %({"payload":{"type":"tool_result","content":"s3cr3t-value"}}\n)

      with_filters { collect(cache_storage_key: presigned_cache) }

      assert_not_includes uploaded_paths, KIRO_TRANSCRIPT
      assert_not_includes uploaded_paths, KIRO_SUB_TRANSCRIPT
      assert_not_includes uploaded_paths, KIRO_SERVER_LOG
      assert_includes uploaded_paths, "/var/log/mitm/http.log", "a filtered log lost its direct upload"
      assert_not_includes @session.session_logs.find_by(name: "sess_3fdd2276.messages.jsonl").file.read,
                          "s3cr3t-value"
      assert_not_includes @session.session_logs.find_by(name: "sess_3fdd2276.sub-0b7e5c1a.jsonl").file.read,
                          "s3cr3t-value"
    end

    # A container whose image predates the masker's `file` command: the masked copy never
    # appears, so the upload fails and the log is read and masked here instead.
    test "falls back to masking here when the container's masker cannot write the copy" do
      hand_out(RECORDED_SECRET)
      @runtime.fs[CLAUDE_TRANSCRIPT] = recording("claude_code_2.1.310_transcript.jsonl")
      @runtime.fail_exec("aixle_redact.py file", stderr: "", exit_code: 1)

      result = with_filters { collect(cache_storage_key: presigned_cache) }

      assert_includes result.failures.join, "fell back to a bounded read"
      assert_no_secret @session.session_logs.find_by(name: "9d000c89.jsonl").file.read
    end

    # The size comes from the container's listing, so a log over the storage limit is one
    # whose listing says so — nobody writes a gigabyte to the fake.
    def list_size(path, bytes)
      @runtime.extend(Module.new do
        define_method(:exec) do |id, cmd, opts = {}|
          stdout, stderr, code = super(id, cmd, opts)
          next [ stdout, stderr, code ] unless cmd.join(" ").include?("for f in")

          [ stdout.map { |out| out.sub(/^#{Regexp.escape(path)}\|\d+$/, "#{path}|#{bytes}") }, stderr, code ]
        end
      end)
    end

    test "keeps a bounded tail of a log over the storage limit instead of uploading it" do
      @runtime.fs["/var/log/mitm/http.log"] = "the tail of a huge log\n"
      list_size("/var/log/mitm/http.log", SessionLogUploader::MAX_SIZE + 1)

      result = with_filters { collect(cache_storage_key: presigned_cache) }

      assert_not_includes uploaded_paths, "/var/log/mitm/http.log"
      assert_equal "the tail of a huge log\n", @session.session_logs.find_by!(name: "http.log").file.read
      assert_not_nil @session.session_logs.find_by(name: "9d000c89.jsonl"), "the other logs stopped at the large one"
      assert_includes result.failures.join, "over the 1 GB a stored log may hold"
      assert_includes @session.session_logs.find_by!(name: LogCollector::REPORT_NAME).file.read, "/var/log/mitm/http.log"
    end

    # The masked copy is what gets stored, and its size comes from the masker; the
    # storage refuses one that grew past its limit.
    test "falls back to the bounded read when an uploaded log cannot be stored" do
      @runtime.extend(Module.new do
        define_method(:exec) do |id, cmd, opts = {}|
          stdout, stderr, code = super(id, cmd, opts)
          next [ stdout, stderr, code ] unless cmd.join(" ").include?("aixle_redact.py file")

          [ [ "#{SessionLogUploader::MAX_SIZE + 1}\n" ], stderr, code ]
        end
      end)

      result = with_filters { collect(cache_storage_key: presigned_cache) }

      assert_includes result.failures.join, "#{CLAUDE_TRANSCRIPT} — uploaded, but could not be stored"
      assert_includes result.failures.join, "is too large (max is 1 GB)"
      assert_equal %({"type":"assistant"}\n), @session.session_logs.find_by!(name: "9d000c89.jsonl").file.read
      assert_not_nil @session.session_logs.find_by(name: "http.log")
    end

    test "falls back to the bounded read when the upload fails, and says so" do
      @runtime.fail_exec("curl", stderr: "curl: (28) timeout", exit_code: 28)

      result = with_filters { collect(cache_storage_key: presigned_cache) }

      assert_includes result.failures.join, "fell back to a bounded read"
      assert_not_nil @session.session_logs.find_by(name: "context.log")
    end
  end
end
