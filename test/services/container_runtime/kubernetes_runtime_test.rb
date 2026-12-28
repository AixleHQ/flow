# frozen_string_literal: true

require "test_helper"
require "open3"
require "rubygems/package"
require "socket"

module ContainerRuntime
  class KubernetesRuntimeTest < ActiveSupport::TestCase
    setup do
      Rails.logger.stubs(:info)
      Rails.logger.stubs(:warn)
      Rails.logger.stubs(:debug)
      @runtime = KubernetesRuntime.new
    end

    # Kubeclient really does hand labels back symbol-keyed. Building a genuine
    # Kubeclient::Resource here is the point: a Hash stand-in would read fine
    # with string keys and hide exactly the bug these guard clauses had.
    def managed_namespace(scope: "project", origin: "aixle-prod")
      Kubeclient::Resource.new(
        metadata: {
          name: "aixle-prod-project-27",
          labels: { "aixle.com/runtime-origin" => origin, "aixle.com/scope" => scope }
        }
      )
    end

    def quota_resource(uid:)
      Kubeclient::Resource.new(metadata: { name: "aixle-resource-quota", namespace: "aixle-prod-project-27", uid: uid })
    end

    def current_terminal_auth_middleware
      Kubeclient::Resource.new(
        spec: { forwardAuth: { trustForwardHeader: false,
                               authResponseHeadersRegex: KubernetesRuntime::TERMINAL_AUTH_RESPONSE_HEADERS_REGEX,
                               addAuthCookiesToResponse: KubernetesRuntime::TERMINAL_AUTH_RESPONSE_COOKIES } }
      )
    end




    test "an API timeout, overload or dropped connection is transient; a refusal or a bug is not" do
      assert @runtime.transient_error?(Kubeclient::HttpError.new(nil, "Timed out connecting to server", nil))
      assert @runtime.transient_error?(Kubeclient::HttpError.new(503, "unavailable", nil))
      assert @runtime.transient_error?(Errno::ECONNREFUSED.new)
      assert_not @runtime.transient_error?(Kubeclient::HttpError.new(403, "forbidden", nil))
      assert_not @runtime.transient_error?(Kubeclient::ResourceNotFoundError.new(404, "gone", nil))
      assert_not @runtime.transient_error?(NoMethodError.new("undefined method"))
    end

    test "pull_image raises when image blank" do
      assert_raises(ArgumentError) { @runtime.pull_image("") }
      assert_raises(ArgumentError) { @runtime.pull_image(nil) }
    end

    test "pull_image returns skipped (no-op for k8s)" do
      result = @runtime.pull_image("alpine:latest")

      assert_equal :skipped, result[:status]
      assert_equal "alpine:latest", result[:image]
      assert_equal 0, result[:duration_seconds]
    end

    test "resolve_container returns handle when given OpenStruct with pod_name" do
      handle = OpenStruct.new(pod_name: "my-pod", namespace: "default")

      result = @runtime.resolve_container(handle)

      assert_equal handle, result
    end

    test "resolve_container returns handle when given object with pod_name" do
      handle = Object.new
      handle.define_singleton_method(:pod_name) { "my-pod" }

      result = @runtime.resolve_container(handle)

      assert_respond_to result, :pod_name
      assert_equal "my-pod", result.pod_name
    end

    test "resolve_container builds handle from string id" do
      result = @runtime.resolve_container("aixle-abc123")

      assert_equal "aixle-abc123", result.pod_name
      assert result.namespace.present?
      assert_equal "main", result.container_name
    end

    test "resolve_container preserves namespace from persisted identifier" do
      result = @runtime.resolve_container("aixle-user-42/terminal-abc123")

      assert_equal "aixle-user-42", result.namespace
      assert_equal "terminal-abc123", result.pod_name
    end

    test "container_identifier returns nil for blank" do
      assert_nil @runtime.container_identifier(nil)
      assert_nil @runtime.container_identifier("")
    end

    test "container_identifier returns string when given string" do
      assert_equal "abc123", @runtime.container_identifier("abc123")
    end

    test "container_identifier returns pod_name when handle has it" do
      handle = OpenStruct.new(pod_name: "my-pod-xyz")

      assert_equal "my-pod-xyz", @runtime.container_identifier(handle)
    end

    test "container_identifier includes namespace when handle has both namespace and pod_name" do
      handle = OpenStruct.new(namespace: "aixle-project-7", pod_name: "my-pod-xyz")

      assert_equal "aixle-project-7/my-pod-xyz", @runtime.container_identifier(handle)
    end

    test "write_file returns false when path blank" do
      refute @runtime.write_file("id", "", "content")
      refute @runtime.write_file("id", nil, "content")
    end

    test "write_file closes only stdin and waits for the remote exit status" do
      handle = OpenStruct.new(namespace: "default", pod_name: "pod", container_name: "main")
      client = FakeExecWebsocket.new
      @runtime.stubs(:resolve_handle).returns(handle)
      @runtime.stubs(:build_exec_url).returns(URI("wss://example.test/exec"))
      @runtime.stubs(:websocket_headers).with(close_stdin: true)
        .returns("Sec-WebSocket-Protocol" => "v5.channel.k8s.io")

      connect = lambda do |_url, headers:, &block|
        assert_equal "v5.channel.k8s.io", headers["Sec-WebSocket-Protocol"]
        block.call(client)
        client.trigger(:open)
        client
      end

      ExecWebsocket.stub(:connect, connect) do
        assert @runtime.write_file(handle, "/tmp/file.txt", "hello")
      end

      assert_includes client.frames, [ 255, 0 ].pack("C*")
      assert client.status_sent, "expected exec to remain open until the status frame"
    end

    test "exec warns when the stream closes before its exit status, and still reports exit 0" do
      handle = OpenStruct.new(namespace: "default", pod_name: "pod", container_name: "main")
      client = FakeExecWebsocket.new
      @runtime.stubs(:build_exec_url).returns(URI("wss://example.test/exec"))
      @runtime.stubs(:websocket_headers).returns({})

      connect = lambda do |_url, **_options, &block|
        block.call(client)
        client.trigger(:open)
        client.trigger(:message, [ 1 ].pack("C") + "partial")
        client.close
        client
      end

      result = nil
      logs = capture_rails_log do
        ExecWebsocket.stub(:connect, connect) { result = @runtime.exec(handle, [ "true" ]) }
      end

      assert_equal [ [ "partial\n" ], [], 0 ], result
      assert_match(%r{Exec stream closed before its exit status: default/pod \(stdin: no\)}, logs)
    end

    test "exec that ends with its exit status does not warn about the stream" do
      handle = OpenStruct.new(namespace: "default", pod_name: "pod", container_name: "main")
      client = FakeExecWebsocket.new
      @runtime.stubs(:build_exec_url).returns(URI("wss://example.test/exec"))
      @runtime.stubs(:websocket_headers).returns({})

      connect = lambda do |_url, **_options, &block|
        block.call(client)
        client.trigger(:open)
        client.trigger(:message, [ 3 ].pack("C") + { status: "Success" }.to_json)
        client.close
        client
      end

      result = nil
      logs = capture_rails_log do
        ExecWebsocket.stub(:connect, connect) { result = @runtime.exec(handle, [ "true" ]) }
      end

      assert_equal 0, result[2]
      assert_no_match(/closed before its exit status/, logs)
    end

    # Temporal cancels an activity by raising into its thread, so the cancellation can
    # land in the connect or in the close — production saw both on 2026-10-15.
    test "exec lets the activity's cancellation through instead of reporting a failed command" do
      handle = OpenStruct.new(namespace: "default", pod_name: "pod", container_name: "main")
      @runtime.stubs(:build_exec_url).returns(URI("wss://example.test/exec"))
      @runtime.stubs(:websocket_headers).returns({})

      cancelled_in_connect = ->(_url, **_options, &_block) { raise Temporalio::Error::CanceledError, "Activity canceled" }
      ExecWebsocket.stub(:connect, cancelled_in_connect) do
        assert_raises(Temporalio::Error::CanceledError) { @runtime.exec(handle, [ "true" ]) }
      end

      client = FakeExecWebsocket.new
      def client.close = raise(Temporalio::Error::CanceledError, "Activity canceled")
      cancelled_in_close = lambda do |_url, **_options, &block|
        block.call(client)
        client.trigger(:message, [ 3 ].pack("C") + { status: "Success" }.to_json)
        client
      end
      ExecWebsocket.stub(:connect, cancelled_in_close) do
        assert_raises(Temporalio::Error::CanceledError) { @runtime.exec(handle, [ "true" ]) }
      end
    end

    test "write_file lets the activity's cancellation through instead of moving on to the next file" do
      cancelled = ->(_url, **_options, &_block) { raise Temporalio::Error::CanceledError, "Activity canceled" }

      with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }) do
        ExecWebsocket.stub(:connect, cancelled) do
          assert_raises(Temporalio::Error::CanceledError) { @runtime.write_file(exec_handle, "/tmp/file.txt", "hello") }
        end
      end
    end

    test "write_file! lets the activity's cancellation through" do
      cancelled = ->(_url, **_options, &_block) { raise Temporalio::Error::CanceledError, "Activity canceled" }

      with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }) do
        ExecWebsocket.stub(:connect, cancelled) do
          assert_raises(Temporalio::Error::CanceledError) { @runtime.write_file!(exec_handle, "/tmp/file.txt", "hello") }
        end
      end
    end

    test "read_file returns nil when path blank" do
      assert_nil @runtime.read_file("id", "")
      assert_nil @runtime.read_file("id", nil)
    end

    class FakeExecWebsocket
      Message = Struct.new(:data)

      attr_reader :frames
      attr_accessor :status_sent

      def initialize
        @callbacks = {}
        @frames = []
        @open = true
        @status_sent = false
      end

      def on(event, &block)
        @callbacks[event] = block
      end

      def trigger(event, data = nil)
        @callbacks.fetch(event).call(Message.new(data))
      end

      def send(frame)
        @frames << frame
        return unless frame == [ 255, 0 ].pack("C*")

        @status_sent = true
        status = { status: "Success" }.to_json
        trigger(:message, [ 3 ].pack("C") + status)
      end

      def closed?
        !@open
      end

      def close
        return unless @open

        @open = false
        trigger(:close)
      end
    end

    test "read_file returns nil when copy_from yields empty archive" do
      @runtime.expects(:copy_from).with("ns/pod", "/workspace/note.txt").returns("")

      assert_nil @runtime.read_file("ns/pod", "/workspace/note.txt")
    end

    test "read_file extracts file matching basename from tar returned by copy_from" do
      tar_io = Tempfile.new("k8s-read-file")
      tar_io.binmode
      Gem::Package::TarWriter.new(tar_io) do |tar|
        tar.add_file_simple("workspace/note.txt", 0o644, 9) { |io| io.write("file body") }
      end
      tar_io.rewind
      tar_bytes = tar_io.read
      tar_io.close!

      @runtime.expects(:copy_from).with("handle", "/workspace/note.txt").returns(tar_bytes)

      assert_equal "file body", @runtime.read_file("handle", "/workspace/note.txt")
    end

    # == Exec against a stand-in API server ==
    #
    # FakeKubernetesExecServer speaks the real channel.k8s.io protocol over a
    # socket, and the runtime reaches it through its ordinary kubeconfig path.

    test "read_file copies a megabyte of binary out of the pod byte for byte" do
      content = Random.bytes(1024 * 1024)
      pod = lambda do |command, _stdin|
        assert_equal [ "/bin/sh", "-c", "tar -cf - -C / workspace/e2e/report.tar.gz" ], command
        [ build_test_tar("workspace/e2e/report.tar.gz", content), "", 0 ]
      end

      with_exec_server(pod) do
        assert_equal content, @runtime.read_file(exec_handle, "/workspace/e2e/report.tar.gz")
      end
    end

    # The byte-at-a-time client this replaced allocated 28M objects here;
    # the bound leaves a wide margin over today's cost.
    test "read_file of a megabyte allocates per chunk, not per byte" do
      tar = build_test_tar("workspace/blob", Random.bytes(1024 * 1024))

      with_exec_server(->(_command, _stdin) { [ tar, "", 0 ] }) do
        before = GC.stat(:total_allocated_objects)
        @runtime.read_file(exec_handle, "/workspace/blob")

        assert_operator GC.stat(:total_allocated_objects) - before, :<, 100_000
      end
    end

    test "write_file streams the archive over stdin, closes only stdin, and reads the exit status" do
      content = Random.bytes(300 * 1024)
      written = {}
      pod = lambda do |command, stdin|
        assert_equal [ "/bin/sh", "-c", "tar -xf - -C /" ], command
        Gem::Package::TarReader.new(StringIO.new(stdin)) do |tar|
          tar.each { |entry| written[entry.full_name] = [ entry.header.mode, entry.read ] }
        end
        [ "", "", 0 ]
      end

      server = with_exec_server(pod) do
        assert @runtime.write_file(exec_handle, "/workspace/.aixle/payload.bin", content, mode: 0o600)
      end

      assert_equal({ "workspace/.aixle/payload.bin" => [ 0o600, content ] }, written)
      assert_equal "v5.channel.k8s.io", server.execs.last.protocol
    end

    # Its caller only learns that the file did not land, so the reason has to be in the log.
    test "write_file that the pod's tar refuses logs why and reports false" do
      refusal = "tar: workspace/db_query.py: Cannot open: Permission denied\n"
      result = nil

      logs = capture_rails_log do
        with_exec_server(->(_command, _stdin) { [ "", refusal, 2 ] }) do
          result = @runtime.write_file(exec_handle, "/workspace/db_query.py", "print(1)")
        end
      end

      assert_equal false, result # rubocop:disable Minitest/RefuteFalse
      assert_match(%r{write_file /workspace/db_query.py into default/pod exited 2: tar: workspace/db_query.py: Cannot open: Permission denied}, logs)
    end

    test "write_file! raises with what the pod's tar said, and does not try again" do
      refusal = "tar: workspace/x.py: Cannot open: Permission denied\n"
      error = nil

      server = with_exec_server(->(_command, _stdin) { [ "", refusal, 2 ] }) do
        error = assert_raises(WriteFileError) { @runtime.write_file!(exec_handle, "/workspace/x.py", "print(1)") }
      end

      assert_equal refusal.strip, error.reason
      assert_includes error.message, refusal.strip
      assert_equal 2, error.exit_code
      assert_predicate error, :permission_denied?
      assert_equal 1, server.execs.size
    end

    test "write_file! writes again when the first exec stalls" do
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      calls = 0
      pod = lambda do |_command, _stdin|
        calls += 1
        Queue.new.pop(timeout: 3) if calls == 1
        [ "", "", 0 ]
      end

      server = with_exec_server(pod) do
        assert @runtime.write_file!(exec_handle, "/tmp/x", "hello", timeout: 1)
      end

      assert_equal 2, server.execs.size
    end

    test "write_file! that stalls twice says so" do
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      error = nil

      server = with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }, stall: :stdin) do
        error = assert_raises(WriteFileError) { @runtime.write_file!(exec_handle, "/tmp/x", "hello", timeout: 1) }
      end

      assert_equal "could not write /tmp/x into the container: exec timed out after 1s (2 attempts)", error.message
      assert_equal 2, server.execs.size
    end

    test "write_file! tries again when the exec could not run, and gives the reason the API server sent" do
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      reason = "error executing command in container: container not running"
      error = nil

      server = with_exec_server(->(_command, _stdin) { [ "", "", reason ] }) do
        error = assert_raises(WriteFileError) { @runtime.write_file!(exec_handle, "/tmp/x", "hello") }
      end

      assert_match(/container not running \(2 attempts\)/, error.message)
      assert_nil error.exit_code
      assert_equal 2, server.execs.size
    end

    test "exec that could not run answers exit 1 and logs why" do
      reason = "error executing command in container: container not running"
      result = nil

      logs = capture_rails_log do
        with_exec_server(->(_command, _stdin) { [ "", "", reason ] }) do
          result = @runtime.exec(exec_handle, [ "true" ], timeout: 5)
        end
      end

      assert_equal 1, result.last
      assert_match("container not running", logs)
    end

    test "write_file! tries again when the connection breaks, and says what broke" do
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      error = nil

      server = with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }, ending: :eof_before_status) do
        error = assert_raises(WriteFileError) { @runtime.write_file!(exec_handle, "/tmp/x", "hello") }
      end

      assert_match(/exec connection failed: .+ \(2 attempts\)/, error.message)
      assert_equal 2, server.execs.size
    end

    test "write_file! tries again when the API server refuses the connection" do
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      connect = ExecWebsocket.method(:connect)
      calls = 0
      refused_once = lambda do |*args, **options, &block|
        calls += 1
        raise Errno::ECONNREFUSED if calls == 1

        connect.call(*args, **options, &block)
      end

      server = with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }) do
        ExecWebsocket.stub(:connect, refused_once) { assert @runtime.write_file!(exec_handle, "/tmp/x", "hello") }
      end

      assert_equal 1, server.execs.size
      assert_equal 2, calls
    end

    test "write_file! puts the whole file in place, and a truncated upload leaves the old one alone" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "it's a script.sh")
        received = nil
        pod = lambda do |command, stdin|
          out, err, status = Open3.capture3(*command, stdin_data: stdin.byteslice(0, received || stdin.bytesize), binmode: true)
          [ out, err, status.exitstatus ]
        end
        content = "x" * 100_000
        owner = { mode: 0o700, uid: Process.uid, gid: Process.gid }

        server = with_exec_server(pod) do
          assert @runtime.write_file!(exec_handle, path, content, **owner)
          received = 50_000
          assert_raises(WriteFileError) { @runtime.write_file!(exec_handle, path, "y" * 100_000, **owner) }
        end

        assert_equal 2, server.execs.size
        assert_equal content, File.read(path)
        assert_equal 0o700, File.stat(path).mode & 0o777
        assert_equal [ File.basename(path) ], Dir.children(dir)
      end
    end

    test "write_file! writes a file whose path is longer than a tar name holds" do
      Dir.mktmpdir do |dir|
        parent = File.join(dir, "d" * 120)
        path = File.join(parent, "script.py")
        pod = lambda do |command, stdin|
          out, err, status = Open3.capture3(*command, stdin_data: stdin, binmode: true)
          [ out, err, status.exitstatus ]
        end

        with_exec_server(pod) do
          assert @runtime.write_file!(exec_handle, path, "print(1)", uid: Process.uid, gid: Process.gid)
        end

        assert_equal "print(1)", File.read(path)
        assert_equal [ "script.py" ], Dir.children(parent)
      end
    end

    test "write_file! refuses a path that is a directory" do
      Dir.mktmpdir do |dir|
        path = File.join(dir, "taken")
        Dir.mkdir(path)
        File.write(File.join(path, "kept.txt"), "kept")
        pod = lambda do |command, stdin|
          out, err, status = Open3.capture3(*command, stdin_data: stdin, binmode: true)
          [ out, err, status.exitstatus ]
        end
        error = nil

        server = with_exec_server(pod) do
          error = assert_raises(WriteFileError) do
            @runtime.write_file!(exec_handle, path, "print(1)", uid: Process.uid, gid: Process.gid)
          end
        end

        assert_match(/is a directory/, error.message)
        assert_equal [ "kept.txt" ], Dir.children(path)
        assert_equal [ "taken" ], Dir.children(dir)
        assert_equal 1, server.execs.size
      end
    end

    test "write_file! tries again when the stream closes without an exit status" do
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      error = nil

      server = with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }, ending: :close_before_status) do
        error = assert_raises(WriteFileError) { @runtime.write_file!(exec_handle, "/tmp/x", "hello") }
      end

      assert_match(/exec connection closed before the exit status \(2 attempts\)/, error.message)
      assert_equal 2, server.execs.size
    end

    test "write_file still counts a stream closed without an exit status as written" do
      with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }, ending: :close_before_status) do
        assert @runtime.write_file(exec_handle, "/tmp/x", "hello")
      end
    end

    test "exec raises a timeout only to a caller that asks" do
      with_exec_server(->(_command, _stdin) { [ "", "", 0 ] }, stall: :stdin) do
        assert_equal 1, @runtime.exec(exec_handle, [ "true" ], timeout: 1).last
        assert_raises(ExecTimeoutError) { @runtime.exec(exec_handle, [ "true" ], timeout: 1, raise_on_timeout: true) }
      end
    end

    test "exec reports the command's stdout, stderr and non-zero exit code" do
      with_exec_server(->(_command, _stdin) { [ "first\nsecond\n", "oops\n", 3 ] }) do
        assert_equal [ [ "first\n", "second\n" ], [ "oops\n" ], 3 ], @runtime.exec(exec_handle, [ "false" ], timeout: 5)
      end
    end

    test "an exec whose connection drops before the exit status fails instead of reading as success" do
      with_exec_server(->(_command, _stdin) { [ "partial", "", 0 ] }, ending: :eof_before_status) do
        assert_equal 1, @runtime.exec(exec_handle, [ "true" ], timeout: 5).last
      end
    end

    test "an exec the API server never answers times out and hangs up" do
      listener = TCPServer.new("127.0.0.1", 0)
      hung_up = Queue.new
      silent = Thread.new do
        socket = listener.accept
        socket.read # returns only once the client closes its end
        hung_up << true
      end

      with_kubeconfig("http://127.0.0.1:#{listener.addr[1]}") do
        assert_equal 1, @runtime.exec(exec_handle, [ "true" ], timeout: 1).last
      end

      assert hung_up.pop(timeout: 5), "the exec left its connection open"
    ensure
      silent&.kill
      listener&.close
    end

    test "a connection that drops after the exit status keeps the command's result" do
      with_exec_server(->(_command, _stdin) { [ "done\n", "", 0 ] }, ending: :eof_after_status) do
        assert_equal [ [ "done\n" ], [], 0 ], @runtime.exec(exec_handle, [ "true" ], timeout: 5)
      end
    end

    test "remove_image is no-op" do
      assert_nil @runtime.remove_image("alpine:latest")
    end

    test "create_container creates pod via core_client" do
      core_mock = mock("core_client")
      @runtime.stubs(:ensure_runtime_namespace_resources)
      core_mock.expects(:create_pod).with do |pod|
        pod.kind == "Pod" &&
          pod.metadata[:name].present? &&
          pod.spec[:containers].first[:image] == "alpine:latest"
      end.returns(true)
      @runtime.stubs(:core_client).returns(core_mock)

      spec = {
        image: "alpine:latest",
        env_vars: [],
        labels: {},
        host_config: {}
      }

      result = @runtime.create_container(spec)

      assert result.pod_name.present?
      assert result.namespace.present?
    end

    test "create_container bootstraps isolated project namespace resources" do
      core_mock = mock("core_client")
      traefik_mock = mock("traefik_client")
      networking_mock = mock("networking_client")
      secret = Kubeclient::Resource.new(
        metadata: { name: "ghcr-pull-secret", namespace: "aixle" },
        type: "kubernetes.io/dockerconfigjson",
        data: { ".dockerconfigjson" => "ZXhhbXBsZQ==" }
      )

      @runtime.stubs(:agents_image_pull_secrets).returns([ "ghcr-pull-secret" ])

      core_mock.expects(:get_namespace).with("aixle-project-77").raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      core_mock.expects(:create_namespace).with do |resource|
        resource.kind == "Namespace" &&
          resource.metadata[:name] == "aixle-project-77" &&
          resource.metadata[:labels]["aixle.com/scope"] == "project"
      end.returns(true)
      core_mock.expects(:get_secret).with("ghcr-pull-secret", "aixle-project-77").raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      core_mock.expects(:get_secret).with("ghcr-pull-secret", "aixle").returns(secret)
      core_mock.expects(:create_secret).with do |resource|
        metadata = resource.metadata.respond_to?(:to_h) ? resource.metadata.to_h : resource.metadata
        data = resource.data.respond_to?(:to_h) ? resource.data.to_h : resource.data

        resource.kind == "Secret" &&
          (metadata[:name] || metadata["name"]) == "ghcr-pull-secret" &&
          (metadata[:namespace] || metadata["namespace"]) == "aixle-project-77" &&
          resource.type == "kubernetes.io/dockerconfigjson" &&
          (data[:".dockerconfigjson"] || data[".dockerconfigjson"]) == "ZXhhbXBsZQ=="
      end.returns(true)
      core_mock.expects(:create_pod).returns(true)
      # Namespace isolation, pull secrets, network policies and per-Pod limits
      # still bootstrap; the ResourceQuota does not — concurrency is the
      # admission queue's job now.
      core_mock.expects(:create_resource_quota).never

      traefik_mock.expects(:get_entity).with("middlewares", "terminal-auth", "aixle-project-77").raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      traefik_mock.expects(:create_entity).with do |kind, resource_type, resource|
        kind == "Middleware" &&
          resource_type == "middlewares" &&
          resource.kind == "Middleware" &&
          resource.metadata[:namespace] == "aixle-project-77" &&
          resource.metadata[:labels]["aixle.com/runtime-origin"] == "aixle"
      end.returns(true)

      %w[
        runtime-default-deny
        runtime-allow-traefik-ingress
        runtime-allow-traefik-view-ingress
        runtime-allow-traefik-upload-ingress
        runtime-allow-pages-app-ingress
        runtime-allow-dns-egress
        runtime-allow-aixle-service-egress
        runtime-allow-mcp-proxy-egress
        runtime-allow-public-internet-egress
      ].each do |name|
        networking_mock.expects(:get_entity).with("networkpolicies", name, "aixle-project-77").raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      end
      9.times do
        networking_mock.expects(:create_entity).with do |kind, resource_type, resource|
          kind == "NetworkPolicy" &&
            resource_type == "networkpolicies" &&
            resource.is_a?(Kubeclient::Resource) &&
            resource.kind == "NetworkPolicy"
        end.returns(true)
      end

      @runtime.stubs(:core_client).returns(core_mock)
      @runtime.stubs(:traefik_client).returns(traefik_mock)
      @runtime.stubs(:networking_client).returns(networking_mock)

      result = @runtime.create_container(
        image: "alpine:latest",
        env_vars: [],
        labels: {},
        host_config: {},
        namespace_context: { project_id: 77, user_id: 5 }
      )

      assert_equal "aixle-project-77", result.namespace
    end

    test "a project namespace lets only the pages service in, and only on the live app port" do
      policy = @runtime.send(:build_pages_app_ingress_network_policy, "aixle-project-77")

      rule = policy.spec.to_h.fetch(:ingress).sole
      source = rule.fetch(:from).sole
      assert_equal({ "app" => "pages" }, source.dig(:podSelector, :matchLabels).stringify_keys)
      assert_equal({ "kubernetes.io/metadata.name" => "aixle" }, source.dig(:namespaceSelector, :matchLabels).stringify_keys)
      assert_equal [ { protocol: "TCP", port: Pages::AppTarget::PORT } ], rule.fetch(:ports)
    end

    test "a project namespace lets its pods out to the MCP proxy, and only on its port" do
      policy = @runtime.send(:build_mcp_proxy_egress_network_policy, "aixle-project-77")

      rule = policy.spec.to_h.fetch(:egress).sole
      target = rule.fetch(:to).sole
      assert_equal({ "app" => "mcp-proxy" }, target.dig(:podSelector, :matchLabels).stringify_keys)
      assert_equal({ "kubernetes.io/metadata.name" => "aixle" }, target.dig(:namespaceSelector, :matchLabels).stringify_keys)
      assert_equal [ { protocol: "TCP", port: 8080 } ], rule.fetch(:ports)
    end

    # The agent node group is opt-in. With nothing configured the emitted pod
    # spec must be exactly what it was before node-pool pinning existed — an
    # empty nodeSelector/tolerations pair, or one naming a node group a cluster
    # does not have, leaves every agent pod Pending.
    test "build_pod emits no nodeSelector or tolerations when no agent node pool is configured" do
      Settings.kubernetes.stubs(:agents_node_pool).returns([])
      Settings.kubernetes.stubs(:agents_image_pull_secrets).returns([])

      pod_spec = build_agent_pod_spec

      assert_equal %i[automountServiceAccountToken enableServiceLinks restartPolicy containers],
                   pod_spec.keys,
                   "unconfigured agent pod spec gained or lost a key"
      assert_not pod_spec.key?(:nodeSelector)
      assert_not pod_spec.key?(:tolerations)
    end

    # An agent pod holds its owner's credentials: nothing in it may escalate
    # (setuid, sudo) or open raw sockets, and the restricted profile is one
    # switch away once every image runs as a non-root user.
    test "build_pod forbids privilege escalation and raw sockets, and restricts fully when asked" do
      Settings.kubernetes.stubs(:agents_node_pool).returns([])
      Settings.kubernetes.stubs(:agents_image_pull_secrets).returns([])

      context = build_agent_pod_spec[:containers].first[:securityContext]
      assert_equal({ allowPrivilegeEscalation: false, capabilities: { drop: [ "NET_RAW" ] } }, context)

      Settings.kubernetes.stubs(:restricted_agent_pods).returns("true")
      context = build_agent_pod_spec[:containers].first[:securityContext]
      assert context[:runAsNonRoot]
      assert_equal [ "ALL" ], context.dig(:capabilities, :drop)
      assert_equal "RuntimeDefault", context.dig(:seccompProfile, :type)
    end

    test "a pod whose image keeps sudo may escalate, and keeps what sudo needs under the restricted profile" do
      Settings.kubernetes.stubs(:agents_node_pool).returns([])
      Settings.kubernetes.stubs(:agents_image_pull_secrets).returns([])

      context = build_agent_pod_spec(privilege_escalation: true)[:containers].first[:securityContext]
      assert_equal({ allowPrivilegeEscalation: true, capabilities: { drop: [ "NET_RAW" ] } }, context)

      Settings.kubernetes.stubs(:restricted_agent_pods).returns("true")
      context = build_agent_pod_spec(privilege_escalation: true)[:containers].first[:securityContext]
      assert_equal({ allowPrivilegeEscalation: true, capabilities: { drop: [ "NET_RAW" ] }, runAsNonRoot: true,
                     seccompProfile: { type: "RuntimeDefault" } }, context)
    end

    # A moving tag under IfNotPresent runs whichever copy a node cached.
    test "an image with a moving tag is pulled on every start; a pinned one keeps the configured policy" do
      Settings.kubernetes.stubs(:image_pull_policy).returns("IfNotPresent")

      {
        "ghcr.io/aixlehq/flow-claude-code" => "Always",
        "ghcr.io/aixlehq/flow-claude-code:latest" => "Always",
        "localhost:5000/flow-codex" => "Always",
        "ghcr.io/aixlehq/flow-claude-code:1a2b3c4" => "IfNotPresent",
        "ghcr.io/aixlehq/flow-claude-code@sha256:#{'a' * 64}" => "IfNotPresent"
      }.each do |image, policy|
        assert_equal policy, @runtime.send(:image_pull_policy_for, image), image
      end
    end

    test "build_pod pins agent pods to the configured node pool and tolerates its matching taint" do
      Settings.kubernetes.stubs(:agents_node_pool).returns([ "aixle.com/workload=agent:NoSchedule" ])

      pod_spec = build_agent_pod_spec
      node_selector = node_selector_from(pod_spec)
      tolerations = tolerations_from(pod_spec)

      assert_equal({ "aixle.com/workload" => "agent" }, node_selector)
      assert_equal [ { key: "aixle.com/workload", operator: "Equal", value: "agent", effect: "NoSchedule" } ],
                   tolerations
      # The selector and the toleration are two views of the same entry: a pod
      # that selects a taint it does not tolerate never schedules.
      assert_equal node_selector, tolerations.to_h { |toleration| [ toleration[:key].to_s, toleration[:value] ] }
    end

    test "build_pod defaults the toleration effect to NoSchedule and skips unparseable node pool entries" do
      Settings.kubernetes.stubs(:agents_node_pool).returns([ "aixle.com/workload=agent", "nonsense" ])

      pod_spec = build_agent_pod_spec

      assert_equal({ "aixle.com/workload" => "agent" }, node_selector_from(pod_spec))
      assert_equal [ { key: "aixle.com/workload", operator: "Equal", value: "agent", effect: "NoSchedule" } ],
                   tolerations_from(pod_spec)
    end

    test "build_pod pins tool pods to the configured node pool too" do
      Settings.kubernetes.stubs(:agents_node_pool).returns([ "aixle.com/workload=agent:NoSchedule" ])
      Settings.kubernetes.stubs(:agents_image_pull_secrets).returns([])

      # Tool containers are created without a container_name, so they get no
      # route token and an `aixle-<hex>` pod name.
      pod_spec = build_agent_pod_spec(container_name: nil, labels: { "aixle.type" => "tool_execution" })

      assert_equal({ "aixle.com/workload" => "agent" }, node_selector_from(pod_spec))
      assert_equal [ { key: "aixle.com/workload", operator: "Equal", value: "agent", effect: "NoSchedule" } ],
                   tolerations_from(pod_spec)
    end

    # -- container_status: is this pod still alive? --
    #
    # Pods run with restartPolicy: Never and no owning controller, so a dead agent
    # either leaves a terminated pod behind or — when its node is gone — no pod at
    # all. Both must read as "gone"; a pod that has simply not been scheduled yet
    # must not.

    test "container_status reports a running pod as running" do
      stub_pod_phase("Running")

      assert_equal :running, @runtime.container_status(pod_handle)
    end

    test "container_status reports a pending pod as starting" do
      stub_pod_phase("Pending")

      assert_equal :starting, @runtime.container_status(pod_handle)
    end

    test "container_status reports a pod that left the Running phase as terminated" do
      stub_pod_phase("Failed")
      assert_equal :terminated, @runtime.container_status(pod_handle)

      stub_pod_phase("Succeeded")
      assert_equal :terminated, @runtime.container_status(pod_handle)
    end

    # Container tools wait on these two; without them every tool run on
    # Kubernetes died with NotImplementedError.
    test "wait_container returns the main container's exit code once it has terminated" do
      terminated = OpenStruct.new(status: OpenStruct.new(phase: "Failed", containerStatuses: [
        OpenStruct.new(name: "main", state: OpenStruct.new(terminated: OpenStruct.new(exitCode: 3)))
      ]))
      core_mock = mock("core_client")
      core_mock.stubs(:get_pod).with("my-pod", "default").returns(terminated)
      @runtime.stubs(:core_client).returns(core_mock)

      assert_equal({ "StatusCode" => 3 }, @runtime.wait_container(pod_handle, 5))
    end

    test "wait_container raises WaitTimeout while the pod is still running" do
      stub_pod_phase("Running")
      @runtime.stubs(:sleep)

      assert_raises(ContainerRuntime::WaitTimeout) { @runtime.wait_container(pod_handle, 0) }
    end

    test "wait_container reports a pod deleted mid-wait as a run with no clean exit" do
      core_mock = mock("core_client")
      core_mock.stubs(:get_pod).raises(Kubeclient::ResourceNotFoundError.new(404, "pods 'my-pod' not found", nil))
      @runtime.stubs(:core_client).returns(core_mock)

      assert_equal({ "StatusCode" => -1 }, @runtime.wait_container(pod_handle, 5))
    end

    test "wait_container gives up on an image the kubelet has failed to pull for a minute" do
      freeze_time
      stub_pod(waiting_pod(reason: "ImagePullBackOff", message: 'Back-off pulling image "alpine:nope"',
                           started: 61.seconds.ago))

      error = assert_raises(ContainerRuntime::ImagePullError) { @runtime.wait_container(pod_handle, 0) }
      assert_equal 'ImagePullBackOff: Back-off pulling image "alpine:nope"', error.message
    end

    test "wait_container leaves a fresh pull failure to the kubelet's own retries" do
      freeze_time
      stub_pod(waiting_pod(reason: "ErrImagePull", started: 5.seconds.ago))

      assert_raises(ContainerRuntime::WaitTimeout) { @runtime.wait_container(pod_handle, 0) }
    end

    test "wait_container gives up at once on an image name that can never resolve" do
      freeze_time
      stub_pod(waiting_pod(reason: "InvalidImageName", started: Time.current))

      assert_raises(ContainerRuntime::ImagePullError) { @runtime.wait_container(pod_handle, 0) }
    end

    test "container_logs reads the main container's log" do
      core_mock = mock("core_client")
      core_mock.expects(:get_pod_log).with("my-pod", "default", container: "main").returns("hello\n")
      @runtime.stubs(:core_client).returns(core_mock)

      assert_equal({ stdout: "hello\n", stderr: "" }, @runtime.container_logs(pod_handle))
    end

    test "a tool run's pod is sized by its host_config limits; an agent's keeps the runtime sizing" do
      tool_spec = { labels: { "aixle.type" => "tool_execution" },
                    host_config: { "Memory" => 536_870_912, "CpuQuota" => 50_000, "CpuPeriod" => 100_000 } }
      sized = @runtime.send(:container_resources, tool_spec)
      assert_equal({ cpu: "500m", memory: "536870912" }, sized[:limits])
      assert_equal sized[:limits], sized[:requests]

      agent_spec = { labels: {}, host_config: { "Memory" => 536_870_912, "CpuQuota" => 50_000 } }
      assert_equal @runtime.send(:runtime_container_resources), @runtime.send(:container_resources, agent_spec)
    end

    test "container_status reports a pod the API no longer knows as missing" do
      core_mock = mock("core_client")
      core_mock.stubs(:get_pod).raises(Kubeclient::ResourceNotFoundError.new(404, "pods 'my-pod' not found", nil))
      @runtime.stubs(:core_client).returns(core_mock)

      assert_equal :missing, @runtime.container_status(pod_handle)
    end

    test "container_status reports unknown rather than dead when the API cannot answer" do
      # An unreachable control plane is not a dead pod: callers only fail sessions
      # on :missing/:terminated.
      core_mock = mock("core_client")
      core_mock.stubs(:get_pod).raises(StandardError.new("connection refused"))
      @runtime.stubs(:core_client).returns(core_mock)

      assert_equal :unknown, @runtime.container_status(pod_handle)
    end

    # -- container_termination: why did it stop? --

    test "container_termination reports an OOM kill with the container's memory limit" do
      stub_pod(Kubeclient::Resource.new(
        spec: { containers: [ { name: "main", resources: { limits: { memory: "4Gi", cpu: "1" } } } ] },
        status: { phase: "Failed", containerStatuses: [
          { name: "main", state: { terminated: { reason: "OOMKilled", exitCode: 137 } } }
        ] }
      ))

      assert_equal({ reason: "OOMKilled", exit_code: 137, memory_limit: "4Gi" },
                   @runtime.container_termination(pod_handle))
    end

    test "container_termination takes an eviction's reason and explanation from the pod" do
      stub_pod(Kubeclient::Resource.new(
        status: { phase: "Failed", reason: "Evicted",
                  message: "The node was low on resource: memory.",
                  containerStatuses: [
                    { name: "main", state: { terminated: { reason: "ContainerStatusUnknown", exitCode: 137 } } }
                  ] }
      ))

      assert_equal({ reason: "Evicted", exit_code: 137, message: "The node was low on resource: memory." },
                   @runtime.container_termination(pod_handle))
    end

    test "container_termination has nothing to say about a pod that is still running" do
      stub_pod_phase("Running")

      assert_nil @runtime.container_termination(pod_handle)
    end

    test "container_termination has nothing to say about a pod the API no longer knows" do
      core_mock = mock("core_client")
      core_mock.stubs(:get_pod).raises(Kubeclient::ResourceNotFoundError.new(404, "pods 'my-pod' not found", nil))
      @runtime.stubs(:core_client).returns(core_mock)

      assert_nil @runtime.container_termination(pod_handle)
    end

    test "stop_container deletes pod" do
      handle = OpenStruct.new(pod_name: "my-pod", namespace: "default")
      core_mock = mock("core_client")
      core_mock.expects(:delete_pod).with("my-pod", "default")

      @runtime.stubs(:core_client).returns(core_mock)

      @runtime.stop_container(handle)
    end

    test "start_container returns handle when no service ports" do
      handle = OpenStruct.new(
        pod_name: "my-pod",
        namespace: "default",
        service_ports: [],
        route_token: nil
      )

      result = @runtime.start_container(handle)

      assert_equal handle, result
    end

    test "create_ingressroute includes ide path with auth middleware only" do
      handle = OpenStruct.new(
        pod_name: "my-pod",
        namespace: "default",
        ingress_name: "my-pod-ingress",
        service_name: "my-pod",
        route_token: "abc123"
      )

      @runtime.stubs(:traefik_entrypoint).returns("websecure")
      @runtime.stubs(:traefik_auth_middleware).returns("terminal-auth")
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:create_entity).with do |kind, resource_type, ingress|
        metadata = ingress.metadata.respond_to?(:to_h) ? ingress.metadata.to_h : ingress.metadata
        spec = ingress.spec.respond_to?(:to_h) ? ingress.spec.to_h : ingress.spec
        routes = spec[:routes] || spec["routes"] || []
        ide_route = routes.find do |route|
          route_hash = route.respond_to?(:to_h) ? route.to_h : route
          match = route_hash[:match] || route_hash["match"]
          match.to_s.include?("/t/abc123/ide")
        end
        ide_route_hash = ide_route.respond_to?(:to_h) ? ide_route.to_h : ide_route
        middlewares = ide_route_hash && (ide_route_hash[:middlewares] || ide_route_hash["middlewares"])
        services = ide_route_hash && (ide_route_hash[:services] || ide_route_hash["services"])
        normalized_middlewares = Array(middlewares).map { |mw| mw.respond_to?(:to_h) ? mw.to_h : mw }
        normalized_services = Array(services).map { |svc| svc.respond_to?(:to_h) ? svc.to_h : svc }

        kind == "IngressRoute" &&
          resource_type == "ingressroutes" &&
          ingress.kind == "IngressRoute" &&
          (metadata[:namespace] || metadata["namespace"]) == "default" &&
          (metadata.dig(:labels, :"aixle.com/runtime-origin") || metadata.dig("labels", "aixle.com/runtime-origin")) == "aixle" &&
          routes.size == 5 &&
          ide_route.present? &&
          normalized_middlewares == [ { name: "terminal-auth" }, { name: "my-pod-ide-compress" } ] &&
          normalized_services == [ { name: "my-pod", namespace: "default", port: 8443 } ]
      end.returns(true)

      @runtime.stubs(:traefik_client).returns(traefik_mock)

      @runtime.send(:create_ingressroute, handle)
    end

    test "build_route matches the host containers are served from" do
      Settings.stubs(:domain).returns("aixle.com")
      Settings.traefik.stubs(:http_base).returns("https://aixle.com")
      handle = OpenStruct.new(route_token: "abc123", service_name: "svc")

      route = @runtime.send(:build_route, handle, "tty", 7681, [ "terminal-auth" ])
      assert_equal "Host(`aixle.com`) && PathPrefix(`/t/abc123/tty`)", route[:match]

      # A sandbox host of their own (ContainerTicket): the routes move with it.
      Settings.traefik.stubs(:http_base).returns("https://t.aixle.com")
      route = @runtime.send(:build_route, handle, "tty", 7681, [ "terminal-auth" ])
      assert_equal "Host(`t.aixle.com`) && PathPrefix(`/t/abc123/tty`)", route[:match]

      Settings.traefik.stubs(:sessions_domain).returns("sandbox.example.net")
      route = @runtime.send(:build_route, handle, "tty", 7681, [ "terminal-auth" ])
      assert_equal "Host(`abc123.sandbox.example.net`) && PathPrefix(`/t/abc123/tty`)", route[:match]
    end

    test "the cors middleware names the app's origin exactly, as a request with cookies needs" do
      Settings.stubs(:protocol).returns("https")
      Settings.stubs(:domain).returns("flow.example.com")
      handle = OpenStruct.new(pod_name: "my-pod", namespace: "default")

      headers = @runtime.send(:build_cors_middleware, handle).spec.headers

      assert_equal [ "https://flow.example.com" ], headers.accessControlAllowOriginList
      assert_includes headers.accessControlAllowMethods, "POST"
      assert headers.accessControlAllowCredentials
    end

    test "build_route falls back to path matcher when no host is configured" do
      Settings.stubs(:domain).returns("")
      Settings.traefik.stubs(:http_base).returns("")
      handle = OpenStruct.new(route_token: "abc123", service_name: "svc")

      route = @runtime.send(:build_route, handle, "tty", 7681, [ "terminal-auth" ])

      assert_equal "PathPrefix(`/t/abc123/tty`)", route[:match]
    end

    test "resource_labels include runtime origin and namespace when provided" do
      @runtime.stubs(:runtime_namespace).returns("aixle-staging")
      labels = @runtime.send(:resource_labels, namespace: "aixle-staging-project-1")

      assert_equal "aixle-staging", labels["aixle.com/runtime-origin"]
      assert_equal "aixle-staging-project-1", labels["aixle.com/runtime-namespace"]
    end

    test "container_identifier truncates a raw container id to 12 chars" do
      container = Object.new
      container.define_singleton_method(:id) { "abcdef0123456789deadbeef" }

      assert_equal "abcdef012345", @runtime.container_identifier(container)
    end

    test "start_container creates only the service when handle has ports but no route token" do
      handle = OpenStruct.new(
        pod_name: "my-pod",
        namespace: "default",
        service_name: "my-pod",
        route_token: nil,
        service_ports: [ 7681 ]
      )

      core_mock = mock("core_client")
      created_service = nil
      core_mock.expects(:create_service).with do |service|
        created_service = service
        true
      end.returns(true)
      @runtime.stubs(:core_client).returns(core_mock)
      # traefik_client intentionally left unstubbed: a routed resource call would
      # blow up, proving the no-route-token branch skips ingress setup entirely.

      result = @runtime.start_container(handle)

      assert_equal handle, result
      metadata = created_service.metadata.respond_to?(:to_h) ? created_service.metadata.to_h : created_service.metadata
      assert_equal "my-pod", metadata[:name] || metadata["name"]
      assert_equal "default", metadata[:namespace] || metadata["namespace"]
    end

    test "start_container creates service, middlewares, and ingressroute for a routed handle" do
      handle = OpenStruct.new(
        pod_name: "my-pod",
        namespace: "default",
        container_name: "main",
        service_name: "my-pod",
        ingress_name: "my-pod-ingress",
        middleware_names: [ "my-pod-tty-strip", "my-pod-fs-strip" ],
        route_token: "abc123",
        service_ports: [ 7681, 4040 ]
      )

      created_service = nil
      core_mock = mock("core_client")
      core_mock.expects(:create_service).with do |service|
        created_service = service
        true
      end.returns(true)

      created_entities = []
      traefik_mock = mock("traefik_client")
      # Auth middleware already present in the namespace -> no create for it.
      traefik_mock.expects(:get_entity).with("middlewares", "terminal-auth", "default").returns(current_terminal_auth_middleware)
      traefik_mock.expects(:create_entity).times(7).with do |kind, resource_type, resource|
        created_entities << [ kind, resource_type, resource ]
        true
      end.returns(true)

      @runtime.stubs(:core_client).returns(core_mock)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      result = @runtime.start_container(handle)

      assert_equal handle, result

      spec = created_service.spec.respond_to?(:to_h) ? created_service.spec.to_h : created_service.spec
      ports = Array(spec[:ports] || spec["ports"]).map { |port| port.respond_to?(:to_h) ? port.to_h : port }
      assert_equal [ 7681, 4040 ], ports.map { |port| port[:port] || port["port"] }
      assert_equal [ 7681, 4040 ], ports.map { |port| port[:targetPort] || port["targetPort"] }

      assert_equal [ *([ "Middleware" ] * 6), "IngressRoute" ], created_entities.map(&:first)
      assert_equal [ *([ "middlewares" ] * 6), "ingressroutes" ], created_entities.map { |entity| entity[1] }
      # The read-only terminal everyone but the owner is sent to.
      view = created_entities.last.last.spec.routes.find { |route| route[:match].to_s.include?("/t/abc123/view") }
      assert_equal 7682, view[:services].first[:port]
      assert_equal [ "terminal-auth", "my-pod-view-strip" ], view[:middlewares].map { |mw| mw[:name] }
      # Pasted images, on a port of their own so the shared file server cannot reach it.
      upload = created_entities.last.last.spec.routes.find { |route| route[:match].to_s.include?("/t/abc123/upload") }
      assert_equal 4041, upload[:services].first[:port]
      assert_equal [ "my-pod-cors", "terminal-auth", "my-pod-upload-strip" ], upload[:middlewares].map { |mw| mw[:name] }
      # The editor's scripts and styles go out compressed, its pages do not.
      compress = created_entities.map(&:last).find { |resource| resource.metadata.name == "my-pod-ide-compress" }
      assert_includes compress.spec.compress.includedContentTypes, "text/javascript"
      refute_includes compress.spec.compress.includedContentTypes, "text/html"
    end

    test "a Service create whose answer timed out is sent again" do
      with_kube_api do
        stub_request(:post, KUBE_SERVICES).to_raise(Net::ReadTimeout).then.to_return { |request| kube_created(request) }

        assert_equal service_handle, @runtime.start_container(service_handle)
      end

      assert_requested :post, KUBE_SERVICES, times: 2
    end

    test "a reset connection and an overloaded API server are retried too" do
      with_kube_api do
        stub_request(:post, KUBE_SERVICES)
          .to_raise(Errno::ECONNRESET)
          .then.to_return(kube_status(503, "ServiceUnavailable", "the server is currently unable to handle the request"))
          .then.to_return { |request| kube_created(request) }

        assert_equal service_handle, @runtime.start_container(service_handle)
      end

      assert_requested :post, KUBE_SERVICES, times: 3
    end

    test "a pod create that timed out after the API server applied it is verified instead of failed" do
      pods = "#{KUBE_API}/namespaces/#{Settings.kubernetes.namespace}/pods"
      applied = nil

      with_kube_api do
        stub_request(:post, pods).to_raise(Net::ReadTimeout).then.to_return do |request|
          applied = JSON.parse(request.body)
          kube_status(409, "AlreadyExists", 'pods "my-pod" already exists')
        end
        stub_request(:get, "#{pods}/my-pod").to_return { json_response(applied.deep_merge("metadata" => { "uid" => "pod-uid" })) }

        handle = @runtime.create_container(image: "alpine:latest", container_name: "my-pod", env_vars: [], labels: {}, host_config: {})

        assert_equal "my-pod", handle.pod_name
      end

      assert_requested :post, pods, times: 2
      assert_requested :get, "#{pods}/my-pod", times: 1
    end

    test "a create gives up once every attempt has timed out" do
      with_kube_api do
        stub_request(:post, KUBE_SERVICES).to_raise(Net::ReadTimeout)

        error = assert_raises(Kubeclient::HttpError) { @runtime.start_container(service_handle) }
        assert_match(/Timed out reading data from server/, error.message)
      end

      assert_requested :post, KUBE_SERVICES, times: KubernetesRuntime::CREATE_ATTEMPTS
    end

    test "a pod pulling its image waits out the pull before the ready window starts" do
      Settings.kubernetes.stubs(:ready_timeout).returns(0)
      Settings.kubernetes.stubs(:image_pull_timeout).returns(60)
      creating = pod_response(phase: "Pending", waiting: { reason: "ContainerCreating" })

      with_kube_api do
        stub_request(:get, KUBE_POD).to_return(creating, creating, creating, pod_response(ready: true))

        assert @runtime.wait_for_ready(pod_handle)
      end

      assert_requested :get, KUBE_POD, times: 4
    end

    test "a readiness poll that cannot connect is repeated, and the pod still turns Ready" do
      with_kube_api do
        stub_request(:get, KUBE_POD).to_raise(Net::OpenTimeout).then
                                    .to_return(pod_response).then
                                    .to_raise(Net::OpenTimeout).then
                                    .to_raise(Errno::ECONNRESET).then
                                    .to_return(pod_response(ready: true))

        assert @runtime.wait_for_ready(pod_handle)
      end

      assert_requested :get, KUBE_POD, times: 5
    end

    test "readiness polling gives up once the API stays unreachable" do
      with_kube_api do
        stub_request(:get, KUBE_POD).to_raise(Net::OpenTimeout)

        error = assert_raises(Kubeclient::HttpError) { @runtime.wait_for_ready(pod_handle) }
        assert_match(/Timed out connecting to server/, error.message)
      end

      assert_requested :get, KUBE_POD, times: KubernetesRuntime::READ_ATTEMPTS
    end

    test "a readiness poll the API refuses is not repeated" do
      with_kube_api do
        stub_request(:get, KUBE_POD).to_return(kube_status(403, "Forbidden", "pods is forbidden"))

        assert_raises(Kubeclient::HttpError) { @runtime.wait_for_ready(pod_handle) }
      end

      assert_requested :get, KUBE_POD, times: 1
    end

    test "a pull that outlasts its budget fails with the kubelet's reason" do
      Settings.kubernetes.stubs(:ready_timeout).returns(60)
      Settings.kubernetes.stubs(:image_pull_timeout).returns(0)

      with_kube_api do
        stub_request(:get, KUBE_POD).to_return(pod_response(phase: "Pending", waiting: {
          reason: "ImagePullBackOff", message: 'Back-off pulling image "registry.test/agent:1.2.3"'
        }))

        error = assert_raises(RuntimeError) { @runtime.wait_for_ready(pod_handle) }
        assert_equal 'Pod failed to start within 0s (ImagePullBackOff: Back-off pulling image "registry.test/agent:1.2.3")',
                     error.message
      end
    end

    test "an image name that can never resolve fails at once, whatever the pull budget" do
      Settings.kubernetes.stubs(:ready_timeout).returns(60)
      Settings.kubernetes.stubs(:image_pull_timeout).returns(240)

      with_kube_api do
        stub_request(:get, KUBE_POD).to_return(pod_response(phase: "Pending", waiting: {
          reason: "InvalidImageName", message: 'couldn\'t parse image name "registry.test/agent:"'
        }))

        error = assert_raises(ImagePullError) { @runtime.wait_for_ready(pod_handle) }
        assert_match(/\AInvalidImageName: /, error.message)
      end

      assert_requested :get, KUBE_POD, times: 1
    end

    test "a created container that never turns Ready fails after the ready window and says why" do
      Settings.kubernetes.stubs(:ready_timeout).returns(0)
      Settings.kubernetes.stubs(:image_pull_timeout).returns(60)

      with_kube_api do
        stub_request(:get, KUBE_POD).to_return(pod_response(waiting: {
          reason: "CrashLoopBackOff", message: "back-off 10s restarting failed container"
        }))

        error = assert_raises(RuntimeError) { @runtime.wait_for_ready(pod_handle) }
        assert_equal "Pod failed to start within 0s (CrashLoopBackOff: back-off 10s restarting failed container)",
                     error.message
      end
    end

    test "a pod no node can take still waits for capacity" do
      Settings.kubernetes.stubs(:ready_timeout).returns(0)
      Settings.kubernetes.stubs(:image_pull_timeout).returns(60)

      with_kube_api do
        stub_request(:get, KUBE_POD).to_return(json_response({
          kind: "Pod", apiVersion: "v1", metadata: { name: "my-pod", namespace: "default" },
          status: { phase: "Pending",
                    conditions: [ { type: "PodScheduled", status: "False", reason: "Unschedulable" } ] }
        }))

        assert_raises(CapacityError) { @runtime.wait_for_ready(pod_handle) }
      end
    end

    test "a quota refusal is not retried and still waits for capacity" do
      pods = "#{KUBE_API}/namespaces/#{Settings.kubernetes.namespace}/pods"

      with_kube_api do
        stub_request(:post, pods).to_return(
          kube_status(403, "Forbidden", 'pods "my-pod" is forbidden: exceeded quota: aixle-resource-quota')
        )

        error = assert_raises(CapacityError) do
          @runtime.create_container(image: "alpine:latest", container_name: "my-pod", env_vars: [], labels: {}, host_config: {})
        end
        assert_equal "namespace_quota", error.reason
      end

      assert_requested :post, pods, times: 1
    end

    test "an invalid object fails at once" do
      with_kube_api do
        stub_request(:post, KUBE_SERVICES).to_return(
          kube_status(422, "Invalid", 'Service "my-pod" is invalid: spec.ports[0].port: Invalid value: 0')
        )

        error = assert_raises(Kubeclient::HttpError) { @runtime.start_container(service_handle) }
        assert_equal 422, error.error_code
      end

      assert_requested :post, KUBE_SERVICES, times: 1
    end

    test "a cancelled activity stops a create instead of retrying it" do
      with_kube_api do
        stub_request(:post, KUBE_SERVICES).to_raise(Temporalio::Error::CanceledError.new("Activity canceled"))

        assert_raises(Temporalio::Error::CanceledError) { @runtime.start_container(service_handle) }
      end

      assert_requested :post, KUBE_SERVICES, times: 1
    end

    test "remove_container tears down ingressroute, middlewares, service, and pod" do
      handle = OpenStruct.new(
        pod_name: "my-pod",
        namespace: "default",
        service_name: "my-pod",
        ingress_name: "my-pod-ingress",
        middleware_names: [ "my-pod-tty-strip", "my-pod-fs-strip" ]
      )

      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:delete_entity).with("ingressroutes", "my-pod-ingress", "default")
      traefik_mock.expects(:delete_entity).with("middlewares", "my-pod-tty-strip", "default")
      traefik_mock.expects(:delete_entity).with("middlewares", "my-pod-fs-strip", "default")

      core_mock = mock("core_client")
      core_mock.expects(:delete_service).with("my-pod", "default")
      core_mock.expects(:delete_pod).with("my-pod", "default").returns(:pod_deleted)

      @runtime.stubs(:traefik_client).returns(traefik_mock)
      @runtime.stubs(:core_client).returns(core_mock)

      result = @runtime.remove_container(handle)

      assert_equal :pod_deleted, result
    end

    # -- Refused exec upgrade (pod gone) --------------------------------------

    test "handshake_status_code reads the HTTP status out of a refused upgrade" do
      handshake = ::WebSocket::Handshake::Client.new(url: "http://127.0.0.1:1/api/v1/pods/x/exec")

      begin
        handshake << "HTTP/1.1 404 Not Found\r\nContent-Type: application/json\r\n\r\n#{POD_NOT_FOUND_BODY}"
      rescue ::WebSocket::Error::Handshake::InvalidStatusCode
        # Whether the gem raises here depends on the global WebSocket.should_raise
        # flag; either way the raw response is now buffered on the handshake,
        # which is the only place the status code survives.
      end

      assert_equal 404, @runtime.send(:handshake_status_code, handshake)
    end

    test "handshake_status_code returns nil when there is nothing to read" do
      assert_nil @runtime.send(:handshake_status_code, nil)

      handshake = ::WebSocket::Handshake::Client.new(url: "http://127.0.0.1:1/api/v1/pods/x/exec")
      assert_nil @runtime.send(:handshake_status_code, handshake)
    end

    test "handshake_error? separates a refused upgrade from a mid-stream failure" do
      assert @runtime.send(:handshake_error?, ::WebSocket::Error::Handshake::InvalidStatusCode.new)
      assert_not @runtime.send(:handshake_error?, IOError.new("closed stream"))
      assert_not @runtime.send(:handshake_error?, "exec timeout after 30s")
    end

    test "exec logs the refused upgrade exactly once and reports a generic failure" do
      handle = OpenStruct.new(pod_name: "terminal-gone", namespace: "aixle-user-1", container_name: "main")

      logs = with_refused_exec_endpoint("404 Not Found") do
        stdout, stderr, exit_code = @runtime.exec(handle, [ "sh", "-c", "true" ], timeout: 5)

        assert_equal [], stdout
        assert_equal [], stderr
        assert_equal 1, exit_code
      end

      # The gem re-raises a failed handshake once per byte left in the HTTP
      # response (~190 lines for this body before the fix); the connection must
      # now be torn down after the first one.
      assert_equal 1, logs.scan("WebSocket handshake failed").size
      assert_equal 0, logs.scan("WebSocket error:").size
      assert_match(%r{aixle-user-1/terminal-gone is unreachable \(exec handshake returned HTTP 404\)}, logs)
    end

    test "exec! raises ContainerUnreachableError carrying the handshake status" do
      handle = OpenStruct.new(pod_name: "terminal-gone", namespace: "aixle-user-1", container_name: "main")

      error = nil
      logs = with_refused_exec_endpoint("404 Not Found") do
        error = assert_raises(ContainerRuntime::ContainerUnreachableError) do
          @runtime.exec!(handle, [ "sh", "-c", "true" ], timeout: 5)
        end
      end

      assert_equal 404, error.status_code
      assert_equal "aixle-user-1/terminal-gone", error.container_identifier
      assert_match(/unreachable/, error.message)
      assert_equal 1, logs.scan("WebSocket handshake failed").size
    end

    test "exec! reports the status of any refused upgrade, not just 404" do
      handle = OpenStruct.new(pod_name: "terminal-gone", namespace: "aixle-user-1", container_name: "main")

      error = nil
      with_refused_exec_endpoint("503 Service Unavailable") do
        error = assert_raises(ContainerRuntime::ContainerUnreachableError) do
          @runtime.exec!(handle, [ "sh", "-c", "true" ], timeout: 5)
        end
      end

      assert_equal 503, error.status_code
    end

    # == Session-object identity labels ==
    #
    # The garbage collector finds a dead session's objects by label, so every
    # object one session owns has to carry the same identity. Before this was
    # uniform only the Pod did, and a dead node's Service/IngressRoute could not
    # be attributed to anything.

    test "every object a session owns carries the same identity labels" do
      handle = OpenStruct.new(
        pod_name: "terminal-abc123",
        namespace: "aixle-project-7",
        container_name: "main",
        service_name: "terminal-abc123",
        ingress_name: "terminal-abc123-ingress",
        middleware_names: [ "terminal-abc123-tty-strip", "terminal-abc123-fs-strip" ],
        route_token: "abc123",
        service_ports: [ 7681, 4040 ]
      )

      created = []
      core_mock = mock("core_client")
      core_mock.expects(:create_service).with { |service| created << service }.returns(true)
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entity).with("middlewares", "terminal-auth", "aixle-project-7").returns(current_terminal_auth_middleware)
      traefik_mock.expects(:create_entity).times(7).with { |_kind, _plural, resource| created << resource }.returns(true)

      @runtime.stubs(:core_client).returns(core_mock)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      @runtime.start_container(handle)
      created << @runtime.send(:build_pod, { image: "alpine", env_vars: [] }, handle)

      assert_equal 9, created.size
      created.each do |resource|
        labels = labels_of(resource)
        assert_equal "aixle-runtime", labels["app"],
                     "#{resource.kind} is missing the runtime app label"
        assert_equal "terminal-abc123", labels["aixle-container"],
                     "#{resource.kind} is missing the per-session identity label"
      end
    end

    test "service selector stays the two pod identity labels so it keeps matching older pods" do
      handle = OpenStruct.new(
        pod_name: "terminal-abc123",
        namespace: "default",
        service_name: "terminal-abc123",
        route_token: nil,
        service_ports: [ 7681 ]
      )

      created_service = nil
      core_mock = mock("core_client")
      core_mock.expects(:create_service).with { |service| created_service = service }.returns(true)
      @runtime.stubs(:core_client).returns(core_mock)

      @runtime.start_container(handle)

      selector = created_service.spec.to_h[:selector].to_h.transform_keys(&:to_s)
      assert_equal({ "app" => "aixle-runtime", "aixle-container" => "terminal-abc123" }, selector)
    end

    test "the shared terminal-auth middleware carries no per-session label, so a sweep cannot select it" do
      middleware = @runtime.send(:build_terminal_auth_middleware, "aixle-project-7")

      labels = labels_of(middleware)
      assert_equal "aixle", labels["aixle.com/runtime-origin"]
      assert_not labels.key?("aixle-container")
    end

    test "the terminal-auth middleware takes Cookie and Authorization from ws_auth instead of the browser" do
      middleware = @runtime.send(:build_terminal_auth_middleware, "aixle-project-7")

      regex = Regexp.new(middleware.spec.forwardAuth.authResponseHeadersRegex)
      assert_match regex, "Cookie"
      assert_match regex, "Authorization"
      assert_match regex, "X-User-Id"
      assert_no_match regex, "Content-Type"
    end

    test "ensure_terminal_auth_middleware creates the middleware when the namespace has none" do
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entity).raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      traefik_mock.expects(:create_entity).with("Middleware", "middlewares", anything).returns(:created)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      assert_equal :created, @runtime.send(:ensure_terminal_auth_middleware, "aixle-project-7")
    end

    test "ensure_network_policy accepts a policy another session created first" do
      policy = @runtime.send(:runtime_network_policies, "aixle-project-7").last
      name = policy.metadata[:name]
      networking_mock = mock("networking_client")
      lookup = sequence("lookup")
      networking_mock.expects(:get_entity).with("networkpolicies", name, "aixle-project-7").in_sequence(lookup)
                     .raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      networking_mock.expects(:create_entity).in_sequence(lookup)
                     .raises(Kubeclient::HttpError.new(409, %(networkpolicies.networking.k8s.io "#{name}" already exists), nil))
      networking_mock.expects(:get_entity).with("networkpolicies", name, "aixle-project-7").in_sequence(lookup).returns(:theirs)
      @runtime.stubs(:networking_client).returns(networking_mock)

      assert_equal :theirs, @runtime.send(:ensure_network_policy, "aixle-project-7", policy)
    end

    test "ensure_namespace accepts a namespace another session created first" do
      core_mock = mock("core_client")
      lookup = sequence("lookup")
      core_mock.expects(:get_namespace).with("aixle-project-7").in_sequence(lookup)
               .raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      core_mock.expects(:create_namespace).in_sequence(lookup)
               .raises(Kubeclient::HttpError.new(409, 'namespaces "aixle-project-7" already exists', nil))
      core_mock.expects(:get_namespace).with("aixle-project-7").in_sequence(lookup).returns(:theirs)
      @runtime.stubs(:core_client).returns(core_mock)

      assert_equal :theirs, @runtime.send(:ensure_namespace, "aixle-project-7", { project_id: 7 })
    end

    test "ensure_image_pull_secret accepts a secret another session created first" do
      source = Kubeclient::Resource.new(type: "kubernetes.io/dockerconfigjson", data: { ".dockerconfigjson" => "ZXhhbXBsZQ==" })
      core_mock = mock("core_client")
      core_mock.expects(:get_secret).with("ghcr-pull-secret", "aixle-project-7").twice
               .raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil)).then.returns(:theirs)
      core_mock.expects(:get_secret).with("ghcr-pull-secret", @runtime.send(:runtime_namespace)).returns(source)
      core_mock.expects(:create_secret).raises(Kubeclient::HttpError.new(409, 'secrets "ghcr-pull-secret" already exists', nil))
      @runtime.stubs(:core_client).returns(core_mock)

      assert_nil @runtime.send(:ensure_image_pull_secret, "aixle-project-7", "ghcr-pull-secret")
    end

    test "ensure_network_policy does not create when the lookup fails for another reason" do
      policy = @runtime.send(:runtime_network_policies, "aixle-project-7").last
      networking_mock = mock("networking_client")
      networking_mock.expects(:get_entity).raises(Kubeclient::HttpError.new(403, "forbidden", nil))
      networking_mock.expects(:create_entity).never
      @runtime.stubs(:networking_client).returns(networking_mock)

      error = assert_raises(Kubeclient::HttpError) { @runtime.send(:ensure_network_policy, "aixle-project-7", policy) }
      assert_equal 403, error.error_code
    end

    test "a bootstrap read that cannot connect is repeated" do
      secret = "#{KUBE_API}/namespaces/aixle-project-7/secrets/ghcr-pull-secret"

      with_kube_api do
        stub_request(:get, secret).to_raise(Net::OpenTimeout).then.to_return(json_response({
          kind: "Secret", apiVersion: "v1", metadata: { name: "ghcr-pull-secret", namespace: "aixle-project-7" }
        }))

        assert_nil @runtime.send(:ensure_image_pull_secret, "aixle-project-7", "ghcr-pull-secret")
      end

      assert_requested :get, secret, times: 2
    end

    test "API discovery that cannot connect is repeated" do
      discovery = "http://kube.test/apis/traefik.io/v1alpha1"

      with_kube_api do
        stub_request(:get, discovery).to_raise(Net::OpenTimeout).then.to_return(json_response({
          kind: "APIResourceList", groupVersion: "traefik.io/v1alpha1",
          resources: [ { name: "middlewares", singularName: "middleware", namespaced: true, kind: "Middleware", verbs: %w[create get] } ]
        }))

        assert @runtime.send(:traefik_client).discovered
      end

      assert_requested :get, discovery, times: 2
    end

    test "a bootstrap read gives up once the API stays unreachable, and creates nothing" do
      secrets = "#{KUBE_API}/namespaces/aixle-project-7/secrets"

      with_kube_api do
        stub_request(:get, "#{secrets}/ghcr-pull-secret").to_raise(Net::OpenTimeout)

        error = assert_raises(Kubeclient::HttpError) do
          @runtime.send(:ensure_image_pull_secret, "aixle-project-7", "ghcr-pull-secret")
        end
        assert_match(/Timed out connecting to server/, error.message)
      end

      assert_requested :get, "#{secrets}/ghcr-pull-secret", times: KubernetesRuntime::READ_ATTEMPTS
      assert_not_requested :post, secrets
    end

    test "a bootstrap create whose answer was lost is repeated, and the conflict it then gets is success" do
      secrets = "#{KUBE_API}/namespaces/aixle-project-7/secrets"

      with_kube_api do
        stub_source_pull_secret
        stub_request(:get, "#{secrets}/ghcr-pull-secret")
          .to_return(json_response({ kind: "Status", code: 404 }, status: 404))
          .then.to_return(json_response({ kind: "Secret", apiVersion: "v1", metadata: { name: "ghcr-pull-secret" } }))
        stub_request(:post, secrets)
          .to_raise(Net::OpenTimeout)
          .then.to_return(json_response({ kind: "Status", code: 409 }, status: 409))

        assert_nil @runtime.send(:ensure_image_pull_secret, "aixle-project-7", "ghcr-pull-secret")
      end

      assert_requested :post, secrets, times: 2
      assert_requested :get, "#{secrets}/ghcr-pull-secret", times: 2
    end

    test "a bootstrap create gives up once the API stays unreachable" do
      secrets = "#{KUBE_API}/namespaces/aixle-project-7/secrets"

      with_kube_api do
        stub_source_pull_secret
        stub_request(:get, "#{secrets}/ghcr-pull-secret").to_return(json_response({ kind: "Status", code: 404 }, status: 404))
        stub_request(:post, secrets).to_raise(Net::OpenTimeout)

        error = assert_raises(Kubeclient::HttpError) do
          @runtime.send(:ensure_image_pull_secret, "aixle-project-7", "ghcr-pull-secret")
        end
        assert_match(/Timed out connecting to server/, error.message)
      end

      assert_requested :post, secrets, times: KubernetesRuntime::CREATE_ATTEMPTS
    end

    test "a bootstrap create whose source cannot be read is tried as often as any create, not once per read attempt" do
      secrets = "#{KUBE_API}/namespaces/aixle-project-7/secrets"
      source = "#{KUBE_API}/namespaces/#{@runtime.send(:runtime_namespace)}/secrets/ghcr-pull-secret"

      with_kube_api do
        stub_request(:get, "#{secrets}/ghcr-pull-secret").to_return(json_response({ kind: "Status", code: 404 }, status: 404))
        stub_request(:get, source).to_raise(Net::OpenTimeout)

        assert_raises(Kubeclient::HttpError) { @runtime.send(:ensure_image_pull_secret, "aixle-project-7", "ghcr-pull-secret") }
      end

      assert_requested :get, source, times: KubernetesRuntime::CREATE_ATTEMPTS
      assert_not_requested :post, secrets
    end

    test "ensure_network_policy raises a create refusal that is not a conflict" do
      policy = @runtime.send(:runtime_network_policies, "aixle-project-7").last
      networking_mock = mock("networking_client")
      networking_mock.expects(:get_entity).raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil))
      networking_mock.expects(:create_entity).raises(Kubeclient::HttpError.new(403, "forbidden", nil))
      @runtime.stubs(:networking_client).returns(networking_mock)

      error = assert_raises(Kubeclient::HttpError) { @runtime.send(:ensure_network_policy, "aixle-project-7", policy) }
      assert_equal 403, error.error_code
    end

    test "ensure_terminal_auth_middleware checks a middleware another session created first" do
      current = current_terminal_auth_middleware
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entity).twice
                  .raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil)).then.returns(current)
      traefik_mock.expects(:create_entity).raises(Kubeclient::HttpError.new(409, "already exists", nil))
      traefik_mock.expects(:patch_entity).never
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      assert_equal current, @runtime.send(:ensure_terminal_auth_middleware, "aixle-project-7")
    end

    test "ensure_terminal_auth_middleware repeats a create whose answer was lost, and takes the conflict as success" do
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      current = current_terminal_auth_middleware
      traefik_mock = mock("traefik_client")
      traefik_mock.stubs(:get_entity).raises(Kubeclient::ResourceNotFoundError.new(404, "not found", nil)).then.returns(current)
      traefik_mock.expects(:create_entity).twice
                  .raises(Kubeclient::HttpError.new(nil, "Timed out connecting to server", nil))
                  .then.raises(Kubeclient::HttpError.new(409, "already exists", nil))
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      assert_equal current, @runtime.send(:ensure_terminal_auth_middleware, "aixle-project-7")
    end

    test "ensure_terminal_auth_middleware repairs a middleware that still forwards the browser's cookies" do
      stale = Kubeclient::Resource.new(spec: { forwardAuth: { authResponseHeadersRegex: "^X-" } })
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entity).returns(stale)
      traefik_mock.expects(:patch_entity).with(
        "middlewares", "terminal-auth",
        { spec: { forwardAuth: { trustForwardHeader: false,
                                 authResponseHeadersRegex: KubernetesRuntime::TERMINAL_AUTH_RESPONSE_HEADERS_REGEX,
                                 addAuthCookiesToResponse: KubernetesRuntime::TERMINAL_AUTH_RESPONSE_COOKIES } } },
        "merge-patch", "aixle-project-7"
      ).returns(:patched)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      assert_equal :patched, @runtime.send(:ensure_terminal_auth_middleware, "aixle-project-7")
    end

    test "the terminal-auth middleware gives ws_auth the path Traefik routes, not one the browser names" do
      middleware = @runtime.send(:build_terminal_auth_middleware, "aixle-project-7")

      assert_equal false, middleware.spec.forwardAuth.trustForwardHeader # rubocop:disable Minitest/RefuteFalse
    end

    test "ensure_terminal_auth_middleware repairs a middleware that still trusts the browser's forwarded headers" do
      stale = current_terminal_auth_middleware
      stale.spec.forwardAuth.trustForwardHeader = true
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entity).returns(stale)
      traefik_mock.expects(:patch_entity).with(
        "middlewares", "terminal-auth", has_entry(spec: has_entry(forwardAuth: has_entry(trustForwardHeader: false))),
        "merge-patch", "aixle-project-7"
      ).returns(:patched)
      runtime = KubernetesRuntime.new(traefik_client: traefik_mock)

      assert_equal :patched, runtime.send(:ensure_terminal_auth_middleware, "aixle-project-7")
    end

    test "ensure_terminal_auth_middleware replaces the middleware when the role may not patch it" do
      stale = Kubeclient::Resource.new(spec: { forwardAuth: { authResponseHeadersRegex: "^X-" } })
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entity).returns(stale)
      traefik_mock.expects(:patch_entity).raises(Kubeclient::HttpError.new(403, "forbidden", nil))
      traefik_mock.expects(:delete_entity).with("middlewares", "terminal-auth", "aixle-project-7")
      traefik_mock.expects(:create_entity).with("Middleware", "middlewares", anything).returns(:replaced)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      assert_equal :replaced, @runtime.send(:ensure_terminal_auth_middleware, "aixle-project-7")
    end

    test "ensure_terminal_auth_middleware leaves a current middleware alone" do
      current = current_terminal_auth_middleware
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entity).returns(current)
      traefik_mock.expects(:patch_entity).never
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      assert_equal current, @runtime.send(:ensure_terminal_auth_middleware, "aixle-project-7")
    end

    def listed_terminal_auth_middleware(namespace, trust_forward_header: false)
      middleware = current_terminal_auth_middleware
      middleware.metadata = { name: "terminal-auth", namespace: namespace }
      middleware.spec.forwardAuth.trustForwardHeader = trust_forward_header
      middleware
    end

    test "reconcile_terminal_auth_middlewares lists this installation's middlewares across the cluster by name and origin" do
      origin = @runtime.send(:runtime_namespace)
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entities).with(
        "Middleware", "middlewares",
        field_selector: "metadata.name=terminal-auth",
        label_selector: "aixle.com/runtime-origin=#{origin}"
      ).returns([])
      runtime = KubernetesRuntime.new(traefik_client: traefik_mock)

      assert_equal({ checked: 0, repaired: 0, failed: 0 }, runtime.reconcile_terminal_auth_middlewares)
    end

    test "reconcile_terminal_auth_middlewares repairs only the stale middlewares" do
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entities).returns([
        listed_terminal_auth_middleware("aixle-project-7", trust_forward_header: true),
        listed_terminal_auth_middleware("aixle-project-8")
      ])
      traefik_mock.expects(:patch_entity).with(
        "middlewares", "terminal-auth", has_entry(spec: has_entry(forwardAuth: has_entry(trustForwardHeader: false))),
        "merge-patch", "aixle-project-7"
      ).once
      runtime = KubernetesRuntime.new(traefik_client: traefik_mock)

      assert_equal({ checked: 2, repaired: 1, failed: 0 }, runtime.reconcile_terminal_auth_middlewares)
    end

    test "reconcile_terminal_auth_middlewares replaces a middleware the role may not patch" do
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entities).returns([ listed_terminal_auth_middleware("aixle-project-7", trust_forward_header: true) ])
      traefik_mock.expects(:patch_entity).raises(Kubeclient::HttpError.new(403, "forbidden", nil))
      traefik_mock.expects(:delete_entity).with("middlewares", "terminal-auth", "aixle-project-7")
      traefik_mock.expects(:create_entity).with("Middleware", "middlewares", responds_with(:metadata, responds_with(:namespace, "aixle-project-7")))
      runtime = KubernetesRuntime.new(traefik_client: traefik_mock)

      assert_equal({ checked: 1, repaired: 1, failed: 0 }, runtime.reconcile_terminal_auth_middlewares)
    end

    test "reconcile_terminal_auth_middlewares counts a failed repair and goes on to the next namespace" do
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:get_entities).returns([
        listed_terminal_auth_middleware("aixle-project-7", trust_forward_header: true),
        listed_terminal_auth_middleware("aixle-project-8", trust_forward_header: true)
      ])
      traefik_mock.expects(:patch_entity).with(anything, anything, anything, anything, "aixle-project-7")
                  .raises(Kubeclient::HttpError.new(422, "invalid", nil))
      traefik_mock.expects(:patch_entity).with(anything, anything, anything, anything, "aixle-project-8")
      runtime = KubernetesRuntime.new(traefik_client: traefik_mock)

      assert_equal({ checked: 2, repaired: 1, failed: 1 }, runtime.reconcile_terminal_auth_middlewares)
    end

    # == Garbage-collection primitives ==

    test "list_session_resources maps labelled objects to session resources in deletion order" do
      core_mock = mock("core_client")
      traefik_mock = mock("traefik_client")

      traefik_mock.expects(:get_entities)
        .with("IngressRoute", "ingressroutes", label_selector: KubernetesRuntime::SESSION_RESOURCE_SELECTOR, as: :raw)
        .returns(items_json([ kube_item("terminal-abc123-ingress", "aixle-project-7", "terminal-abc123") ]))
      traefik_mock.expects(:get_entities)
        .with("Middleware", "middlewares", label_selector: KubernetesRuntime::SESSION_RESOURCE_SELECTOR, as: :raw)
        .returns(items_json([ kube_item("terminal-abc123-tty-strip", "aixle-project-7", "terminal-abc123") ]))
      core_mock.expects(:get_entities)
        .with("Service", "services", label_selector: KubernetesRuntime::SESSION_RESOURCE_SELECTOR, as: :raw)
        .returns(items_json([ kube_item("terminal-abc123", "aixle-project-7", "terminal-abc123") ]))
      core_mock.expects(:get_entities)
        .with("Pod", "pods", label_selector: KubernetesRuntime::SESSION_RESOURCE_SELECTOR, as: :raw)
        .returns(items_json([ kube_item("terminal-abc123", "aixle-project-7", "terminal-abc123") ]))

      @runtime.stubs(:core_client).returns(core_mock)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      resources = @runtime.list_session_resources

      assert_equal %w[IngressRoute Middleware Service Pod], resources.map(&:kind)
      assert_equal [ "abc123" ], resources.map(&:route_token).uniq
      assert_equal [ "aixle-project-7" ], resources.map(&:namespace).uniq
      assert_equal Time.zone.parse("2026-08-09T10:00:00Z"), resources.first.created_at
      assert_equal "terminal-abc123-ingress", resources.first.name
    end

    test "list_session_resources leaves the route token nil for a pod that is not an agent session" do
      resources = stub_listing([ kube_item("aixle-tool-xyz", "aixle", "aixle-tool-xyz") ])

      assert_nil resources.first.route_token
      assert_equal "aixle-tool-xyz", resources.first.name
    end

    test "list_session_resources reports nothing for a kind the API refuses to list" do
      core_mock = mock("core_client")
      traefik_mock = mock("traefik_client")
      traefik_mock.stubs(:get_entities).raises(StandardError.new("forbidden"))
      core_mock.stubs(:get_entities).raises(StandardError.new("forbidden"))
      @runtime.stubs(:core_client).returns(core_mock)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      assert_empty @runtime.list_session_resources
    end

    test "delete_session_resource routes each kind to its client and plural" do
      core_mock = mock("core_client")
      traefik_mock = mock("traefik_client")
      traefik_mock.expects(:delete_entity).with("ingressroutes", "terminal-abc123-ingress", "aixle-project-7")
      traefik_mock.expects(:delete_entity).with("middlewares", "terminal-abc123-tty-strip", "aixle-project-7")
      core_mock.expects(:delete_entity).with("services", "terminal-abc123", "aixle-project-7")
      core_mock.expects(:delete_entity).with("pods", "terminal-abc123", "aixle-project-7")
      @runtime.stubs(:core_client).returns(core_mock)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      names = {
        "IngressRoute" => "terminal-abc123-ingress",
        "Middleware" => "terminal-abc123-tty-strip",
        "Service" => "terminal-abc123",
        "Pod" => "terminal-abc123"
      }

      names.each do |kind, name|
        resource = SessionResource.new(kind: kind, name: name, namespace: "aixle-project-7", route_token: "abc123")
        assert @runtime.delete_session_resource(resource), "#{kind} should report deleted"
      end
    end

    test "delete_session_resource treats an already-gone object as success and a failure as false" do
      core_mock = mock("core_client")
      core_mock.expects(:delete_entity).with("pods", "gone", nil)
        .raises(Kubeclient::ResourceNotFoundError.new(404, "Not Found", nil))
      core_mock.expects(:delete_entity).with("pods", "broken", nil).raises(StandardError.new("boom"))
      @runtime.stubs(:core_client).returns(core_mock)

      assert @runtime.delete_session_resource(SessionResource.new(kind: "Pod", name: "gone"))
      assert_not @runtime.delete_session_resource(SessionResource.new(kind: "Pod", name: "broken"))
      assert_not @runtime.delete_session_resource(SessionResource.new(kind: "Pod", name: ""))
      assert_not @runtime.delete_session_resource(SessionResource.new(kind: "Namespace", name: "aixle"))
    end

    private

    # Builds the pod the way create_container does — real handle, real pod-spec
    # builder — and hands back the pod spec as a plain Hash. No API calls: only
    # settings are read on this path.
    def build_agent_pod_spec(container_name: "terminal-abc123", **extra)
      spec = {
        image: "alpine:latest",
        env_vars: [],
        labels: {},
        host_config: {},
        container_name: container_name,
        **extra
      }
      handle = @runtime.send(:build_handle, spec)
      pod = @runtime.send(:build_pod, spec, handle)

      pod.spec.respond_to?(:to_h) ? pod.spec.to_h : pod.spec
    end

    # Kubeclient::Resource symbolizes keys on the way in; normalize back so the
    # assertions read as the YAML Kubernetes actually receives.
    def node_selector_from(pod_spec)
      selector = pod_spec[:nodeSelector]
      selector = selector.to_h if selector.respond_to?(:to_h)
      selector.transform_keys(&:to_s)
    end

    def tolerations_from(pod_spec)
      Array(pod_spec[:tolerations]).map do |toleration|
        hash = toleration.respond_to?(:to_h) ? toleration.to_h : toleration
        hash.transform_keys(&:to_sym)
      end
    end

    # A resolved handle, so the status lookup is the only API call under test.
    def pod_handle
      OpenStruct.new(pod_name: "my-pod", namespace: "default")
    end

    def stub_pod_phase(phase)
      core_mock = mock("core_client")
      core_mock.stubs(:get_pod).with("my-pod", "default").returns(
        OpenStruct.new(status: OpenStruct.new(phase: phase))
      )
      @runtime.stubs(:core_client).returns(core_mock)
      core_mock
    end

    def stub_pod(pod)
      core_mock = mock("core_client")
      core_mock.stubs(:get_pod).with("my-pod", "default").returns(pod)
      @runtime.stubs(:core_client).returns(core_mock)
    end

    def waiting_pod(reason:, started:, message: nil)
      Kubeclient::Resource.new(status: { phase: "Pending", startTime: started.utc.iso8601, containerStatuses: [
        { name: "main", state: { waiting: { reason: reason, message: message }.compact } }
      ] })
    end

    POD_NOT_FOUND_BODY = {
      kind: "Status",
      apiVersion: "v1",
      metadata: {},
      status: "Failure",
      message: 'pods "terminal-gone" not found',
      reason: "NotFound",
      details: { name: "terminal-gone", kind: "pods" },
      code: 404
    }.to_json.freeze

    # Stands in for the Kubernetes API server refusing the exec upgrade: a real
    # TCP listener answering with a non-101 status, driven through the real
    # websocket gem. Nothing vendor-owned is stubbed (docs/testing.md R2) — the
    # runtime's own k8s client is pointed at the listener instead.
    def with_refused_exec_endpoint(status_line)
      server = TCPServer.new("127.0.0.1", 0)
      port = server.addr[1]

      acceptor = Thread.new do
        Thread.current.report_on_exception = false
        socket = server.accept
        loop do
          line = socket.gets
          break if line.nil? || line == "\r\n"
        end
        socket.write(
          "HTTP/1.1 #{status_line}\r\n" \
          "Content-Type: application/json\r\n" \
          "Content-Length: #{POD_NOT_FOUND_BODY.bytesize}\r\n" \
          "\r\n#{POD_NOT_FOUND_BODY}"
        )
        socket.flush
        # Hold the connection open so the client, not the server, decides when
        # the exchange ends — that is the behaviour under test.
        socket.read
      rescue StandardError
        nil # the client hung up; nothing left for this listener to do
      end

      @runtime.stubs(:core_client).returns(Kubeclient::Client.new("http://127.0.0.1:#{port}/api", "v1"))

      capture_rails_log { yield }
    ensure
      acceptor&.kill
      server&.close
    end

    def exec_handle
      OpenStruct.new(namespace: "default", pod_name: "pod", container_name: "main")
    end

    def with_exec_server(pod, **options)
      server = FakeKubernetesExecServer.new(**options, &pod).start
      with_kubeconfig(server.base_url) { yield server }
      assert_empty server.errors
      server
    ensure
      server&.stop
    end

    def with_kubeconfig(server_url)
      kubeconfig = Tempfile.new([ "kubeconfig", ".yml" ])
      kubeconfig.write({
        "apiVersion" => "v1", "kind" => "Config", "current-context" => "fake",
        "clusters" => [ { "name" => "fake", "cluster" => { "server" => server_url } } ],
        "contexts" => [ { "name" => "fake", "context" => { "cluster" => "fake", "user" => "fake" } } ],
        "users" => [ { "name" => "fake", "user" => {} } ]
      }.to_yaml)
      kubeconfig.flush
      Settings.kubernetes.stubs(:service_account_token_path).returns("/nonexistent/token")
      Settings.kubernetes.stubs(:kubeconfig_path).returns(kubeconfig.path)
      yield
    ensure
      kubeconfig&.close!
    end

    KUBE_API = "http://kube.test/api/v1"
    KUBE_SERVICES = "#{KUBE_API}/namespaces/default/services".freeze
    KUBE_POD = "#{KUBE_API}/namespaces/default/pods/my-pod".freeze

    def pod_response(phase: "Running", ready: false, waiting: nil)
      state = waiting ? { waiting: waiting } : { running: { startedAt: "2026-12-02T15:00:00Z" } }
      json_response({
        kind: "Pod", apiVersion: "v1", metadata: { name: "my-pod", namespace: "default" },
        status: {
          phase: phase,
          conditions: [ { type: "PodScheduled", status: "True" }, { type: "Ready", status: ready ? "True" : "False" } ],
          containerStatuses: [ { name: "main", ready: ready, state: state } ]
        }
      })
    end

    # The runtime's own client against a WebMock'd API server, so a timeout
    # reaches the runtime the way kubeclient really raises it.
    def with_kube_api(&)
      Settings.kubernetes.stubs(:ready_interval).returns(0)
      Settings.kubernetes.stubs(:api_retry_interval).returns(0)
      stub_request(:get, KUBE_API).to_return(json_response({
        kind: "APIResourceList", groupVersion: "v1",
        resources: [
          { name: "pods", singularName: "", namespaced: true, kind: "Pod", verbs: %w[create get] },
          { name: "services", singularName: "", namespaced: true, kind: "Service", verbs: %w[create get] },
          { name: "secrets", singularName: "", namespaced: true, kind: "Secret", verbs: %w[create get] }
        ]
      }))
      with_kubeconfig("http://kube.test", &)
    end

    def stub_source_pull_secret
      stub_request(:get, "#{KUBE_API}/namespaces/#{@runtime.send(:runtime_namespace)}/secrets/ghcr-pull-secret")
        .to_return(json_response({ kind: "Secret", apiVersion: "v1", type: "kubernetes.io/dockerconfigjson",
                                   data: { ".dockerconfigjson" => "ZXhhbXBsZQ==" } }))
    end

    def service_handle
      OpenStruct.new(pod_name: "my-pod", namespace: "default", service_name: "my-pod", route_token: nil,
                     service_ports: [ 7681 ])
    end

    def kube_created(request)
      json_response(JSON.parse(request.body).deep_merge("metadata" => { "uid" => "created-uid" }), status: 201)
    end

    def kube_status(code, reason, message)
      json_response({ kind: "Status", apiVersion: "v1", metadata: {}, status: "Failure",
                      message: message, reason: reason, code: code }, status: code)
    end

    def json_response(body, status: 200)
      { status: status, body: body.to_json, headers: { "Content-Type" => "application/json" } }
    end

    def capture_rails_log
      buffer = StringIO.new
      previous = Rails.logger
      Rails.logger = ActiveSupport::Logger.new(buffer)
      yield
      buffer.string
    ensure
      Rails.logger = previous
    end

    def labels_of(resource)
      (resource.metadata.to_h[:labels] || {}).to_h.transform_keys(&:to_s)
    end

    def stub_listing(items)
      core_mock = mock("core_client")
      traefik_mock = mock("traefik_client")
      traefik_mock.stubs(:get_entities).returns(items_json([]))
      core_mock.stubs(:get_entities).returns(items_json([]))
      core_mock.stubs(:get_entities)
        .with("Pod", "pods", label_selector: KubernetesRuntime::SESSION_RESOURCE_SELECTOR, as: :raw)
        .returns(items_json(items))
      @runtime.stubs(:core_client).returns(core_mock)
      @runtime.stubs(:traefik_client).returns(traefik_mock)

      @runtime.list_session_resources
    end

    def items_json(items)
      { "items" => items }.to_json
    end

    def kube_item(name, namespace, container_label)
      {
        "metadata" => {
          "name" => name,
          "namespace" => namespace,
          "creationTimestamp" => "2026-08-09T10:00:00Z",
          "labels" => { "app" => "aixle-runtime", "aixle-container" => container_label }
        }
      }
    end

    def build_test_tar(filename, content)
      io = StringIO.new
      io.binmode
      Gem::Package::TarWriter.new(io) do |tar|
        tar.add_file_simple(filename, 0o644, content.bytesize) { |f| f.write(content) }
      end
      io.string
    end
  end
end
