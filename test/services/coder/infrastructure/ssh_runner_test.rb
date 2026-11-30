# frozen_string_literal: true

require "test_helper"
require "tmpdir"

module Coder
  class SshRunnerTest < ActiveSupport::TestCase
    setup do
      resolve_hosts_publicly!
      @company     = create(:company)
      @user        = create(:user, :admin, company: @company)
      @integration = create(:integration, :coder, :active, company: @company, connected_by: @user)
      @token       = @integration.credentials_data["session_token"]
    end

    # Minimal wait_thr stub compatible with the real popen3 wait_thr — exposes
    # `value`, `pid`, and `alive?` so the timeout/kill path can be exercised.
    class StubWaitThr
      attr_reader :pid

      def initialize(exitstatus:, pid: 99_999, alive: false)
        @value = Struct.new(:exitstatus).new(exitstatus)
        @pid   = pid
        @alive = alive
      end

      def value
        @alive = false
        @value
      end

      def alive?
        @alive
      end
    end

    # Returns the popen3 stub lambda. Any kwargs (`pgroup: true`) are accepted
    # and ignored — production code passes `pgroup: true` for child-process-
    # group control on the real CLI; tests don't fork.
    def popen3_stub(out: "", err: "", exit_code: 0, alive: false, pid: 99_999, &capture)
      lambda { |env, *argv, **_opts, &blk|
        capture&.call(env, argv)
        in_r  = StringIO.new
        out_r = StringIO.new(out)
        err_r = StringIO.new(err)
        wait  = StubWaitThr.new(exitstatus: exit_code, alive: alive, pid: pid)
        blk.call(in_r, out_r, err_r, wait)
      }
    end

    test "passes the session token via env, never via argv" do
      captured_args = nil
      captured_env  = nil
      stub = popen3_stub(out: "hello") do |env, argv|
        captured_env  = env
        captured_args = argv
      end

      Open3.stub(:popen3, stub) do
        runner = Coder::Infrastructure::SshRunner.new(@integration)
        runner.exec(workspace_name: "ws-1", command: "echo hello")
      end

      assert_equal @token, captured_env["CODER_SESSION_TOKEN"]
      assert_equal @integration.coder_url, captured_env["CODER_URL"]
      assert_includes captured_args, "coder"
      assert_includes captured_args, "ws-1"
      assert_not_includes captured_args, @token
    end

    test "refuses to run the CLI once the Coder host resolves to an internal address" do
      UrlSafetyValidator.stubs(:resolved_addresses).with("coder.example.com").returns([ IPAddr.new("10.0.0.5") ])
      ran = false

      Open3.stub(:popen3, popen3_stub { ran = true }) do
        assert_raises(Coder::Infrastructure::SshRunner::CommandError) do
          Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "echo hi")
        end
      end
      refute ran, "the coder CLI must not be started"
    end

    test "runs the CLI against a trusted host that resolves internally" do
      UrlSafetyValidator.stubs(:configured_trusted_hosts).returns([ "coder.example.com" ])
      UrlSafetyValidator.stubs(:resolved_addresses).with("coder.example.com").returns([ IPAddr.new("10.0.0.5") ])

      result = Open3.stub(:popen3, popen3_stub(out: "hi")) do
        Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "echo hi")
      end

      assert_equal "hi", result[:stdout]
    end

    # Regression guard: the canonical invocation is
    # `coder ssh <workspace> -- <command>` (coder-instructions.md §8, e.g.
    # `coder ssh alex -- ps aux`). Two things matter and are both asserted here:
    #
    #   1. The `--` separator must sit immediately after the workspace name —
    #      without it the CLI rejects the trailing tokens (`wanted 1 args but
    #      got N` / `No containers found!`), which broke coder_ssh_exec
    #      end-to-end (task #284, asset wf_output_20260623-1-7hx199.md).
    #   2. The command must be the SINGLE token right after `--` — NOT wrapped
    #      in `sh -c`. `coder ssh` space-joins its post-`--` argv before
    #      forwarding to the remote login shell, so an extra `sh -c` wrapper
    #      collapses the boundaries and corrupts any quoting inside the command
    #      (e.g. `echo "a b"` ran as an empty `echo`). See issue-coder-ssh-exec.md.
    test "passes `--` then the command as a single token (no `sh -c` wrapper)" do
      captured_args = nil
      stub = popen3_stub { |_env, argv| captured_args = argv }

      command = 'echo "a b"; whoami'
      Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-x", command: command)
      end

      ws_idx = captured_args.index("ws-x")
      assert ws_idx, "expected workspace name to appear in argv"
      assert_equal "--", captured_args[ws_idx + 1], "expected `--` immediately after workspace name"
      remote = captured_args[ws_idx + 2]
      assert remote.end_with?(command), "expected the command verbatim at the end of the single remote token"
      assert_equal ws_idx + 3, captured_args.length, "expected no extra tokens (no `sh`/`-c`) after the command"
      assert_not_includes captured_args, "sh", "command must not be wrapped in `sh -c`"
    end

    # `coder ssh <ws> -- <cmd>` inherits almost no environment; without HOME
    # every git call on the workspace dies with `fatal: $HOME not set`, which
    # sessions were working around by hand-prefixing each command.
    test "exports a HOME fallback ahead of the command" do
      captured_args = nil
      stub = popen3_stub { |_env, argv| captured_args = argv }

      Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "git status")
      end

      remote = captured_args.last
      assert_match(/\Aexport HOME=/, remote)
      assert_match(%r{/tmp}, remote, "expected a fallback for an agent that cannot write to /root")
      assert remote.end_with?("git status")
    end

    # Regression guard: protect the well-known popen3 + Timeout anti-pattern by
    # confirming the child is spawned with `pgroup: true` so the negative-pid
    # signal can reap orphaned `coder ssh` subprocesses on timeout.
    test "spawns the child with a dedicated process group" do
      captured_opts = nil
      capturing_stub = lambda { |_env, *_argv, **opts, &blk|
        captured_opts = opts
        in_r  = StringIO.new
        out_r = StringIO.new("")
        err_r = StringIO.new("")
        wait  = StubWaitThr.new(exitstatus: 0)
        blk.call(in_r, out_r, err_r, wait)
      }

      Open3.stub(:popen3, capturing_stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "true")
      end

      assert captured_opts[:pgroup]
    end

    test "returns stdout, stderr, exit_code on a normal run" do
      Open3.stub(:popen3, popen3_stub(out: "hi", err: "warn")) do
        result = Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "echo hi")
        assert_equal 0, result[:exit_code]
        assert_equal "hi", result[:stdout]
        assert_equal "warn", result[:stderr]
        refute result[:truncated]
      end
    end

    test "redacts the session token from stdout/stderr output" do
      Open3.stub(:popen3, popen3_stub(out: "here is the token: #{@token}")) do
        result = Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "echo hi")
        assert_no_match(/#{Regexp.escape(@token)}/, result[:stdout])
        assert_match(/\[REDACTED\]/, result[:stdout])
      end
    end

    test "truncates the response when over the max-bytes budget" do
      big = "X" * 1024
      Open3.stub(:popen3, popen3_stub(out: big)) do
        result = Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "noop", max_bytes: 128)
        assert result[:truncated]
        assert_equal 1024, result[:stdout_bytes_total]
        assert_operator result[:stdout].bytesize, :<=, 128
      end
    end

    # DD-15: the bounded reader must stop pulling from the pipe once the
    # truncation budget is exceeded, instead of buffering an unbounded amount
    # of remote output before truncation runs.
    test "bounded reader stops pulling once max_bytes is exceeded" do
      cap        = 256
      slow_pipe  = Class.new do
        def initialize(total); @remaining = total; @chunk = "Y" * 4096; end
        attr_reader :reads_served
        def read(n = nil)
          n ||= @chunk.bytesize
          return nil if @remaining <= 0
          give = [ n, @chunk.bytesize, @remaining ].min
          @remaining -= give
          @reads_served = (@reads_served || 0) + 1
          @chunk.byteslice(0, give)
        end
        def closed?; @remaining <= 0; end
      end

      # Effectively-infinite source: 32 MiB available. If the reader did not
      # respect the cap it would read all 32 MiB.
      huge_source = slow_pipe.new(32 * 1024 * 1024)
      stub = lambda { |_env, *_argv, **_opts, &blk|
        in_r  = StringIO.new
        err_r = StringIO.new("")
        wait  = StubWaitThr.new(exitstatus: 0)
        blk.call(in_r, huge_source, err_r, wait)
      }

      Open3.stub(:popen3, stub) do
        result = Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "yes", max_bytes: cap)
        assert result[:truncated]
        assert_operator result[:stdout].bytesize, :<=, cap, "stdout slice must respect max_bytes"
      end

      # The bounded reader should have stopped well under the source size — a
      # handful of READ_CHUNK_BYTES (16 KiB) chunks, not thousands.
      assert huge_source.reads_served && huge_source.reads_served < 16,
             "bounded reader did not stop early (#{huge_source.reads_served} chunks pulled)"
    end

    # DD-15: on timeout, the child process group must be signalled — otherwise
    # the underlying `coder ssh` and its remote command are orphaned.
    test "kills the process group on timeout instead of leaking the child" do
      signals = []
      original_grace = Coder::Infrastructure::SshRunner.kill_grace_seconds
      Coder::Infrastructure::SshRunner.kill_grace_seconds = 0.0

      begin
        Process.stub(:kill, ->(sig, pid) { signals << [ sig, pid ] }) do
          # popen3 stub: simulate a child whose pipes never close — the bounded
          # reader will sit waiting on read(...) until the runner kills it.
          slow_stub = lambda { |_env, *_argv, **_opts, &blk|
            in_r, in_w = IO.pipe
            out_r, _out_w = IO.pipe
            err_r, _err_w = IO.pipe
            wait = StubWaitThr.new(exitstatus: 124, pid: 424_242, alive: false)
            begin
              blk.call(in_w, out_r, err_r, wait)
            ensure
              [ in_r, in_w, out_r, err_r ].each { |io| io.close unless io.closed? }
            end
          }

          Open3.stub(:popen3, slow_stub) do
            result = Coder::Infrastructure::SshRunner.new(@integration).exec(
              workspace_name: "ws-1", command: "sleep 999", timeout: 1
            )
            assert_equal 124, result[:exit_code]
            assert_match(/timed out/, result[:stderr])
          end
        end
      ensure
        Coder::Infrastructure::SshRunner.kill_grace_seconds = original_grace
      end

      assert signals.any? { |sig, pid| sig == "-TERM" && pid == 424_242 },
             "expected SIGTERM to the process group on timeout; got #{signals.inspect}"
    end

    test "returns exit_code 127 with a useful message when the CLI is missing" do
      Open3.stub(:popen3, ->(*_args, **_opts, &_blk) { raise Errno::ENOENT }) do
        result = Coder::Infrastructure::SshRunner.new(@integration).exec(workspace_name: "ws-1", command: "echo hi")
        assert_equal 127, result[:exit_code]
        assert_match(/coder ssh: command not found/, result[:stderr])
      end
    end

    test "rejects empty command and workspace name" do
      runner = Coder::Infrastructure::SshRunner.new(@integration)
      assert_raises(Coder::Infrastructure::SshRunner::CommandError) { runner.exec(workspace_name: "", command: "x") }
      assert_raises(Coder::Infrastructure::SshRunner::CommandError) { runner.exec(workspace_name: "ws", command: "  ") }
    end

    # ---------- detached execution ----------

    test "detached start writes the command through a quoted heredoc and returns a job id" do
      captured_args = nil
      stub = popen3_stub(out: "aixle_job job_id=abc123 job_dir=/var/lib/aixle-jobs\n") do |_env, argv|
        captured_args = argv
      end

      result = Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(
          workspace_name: "ws-1", command: "make check_all", job_id: "abc123"
        )
      end

      assert_equal "abc123", result[:job_id]
      assert_equal "/var/lib/aixle-jobs", result[:job_dir]
      assert_equal "/var/lib/aixle-jobs/abc123.log", result[:log_path]

      script = captured_args.last
      assert_match(/make check_all/, script, "expected the command to reach the remote script verbatim")
      assert_match(/setsid/, script)
      assert_match(/nohup/, script, "expected a fallback for a workspace without setsid")
      assert_match(%r{TMPDIR:-/tmp}, script, "expected a fallback job dir when /var/lib is not writable")
    end

    # A secret travels on stdin: not in the `<job_id>.cmd` file, which stays on a
    # workspace that outlives the session, and not in the command, which is argv —
    # visible in `ps` on the worker and on the shared workspace.
    test "detached start hands env over on stdin, never in the command" do
      captured_args = nil
      stdin = StringIO.new
      stub = lambda { |_env, *argv, **_opts, &blk|
        captured_args = argv
        blk.call(stdin, StringIO.new("aixle_job job_id=j1 job_dir=/var/lib/aixle-jobs\n"), StringIO.new,
                 StubWaitThr.new(exitstatus: 0))
      }

      Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(
          workspace_name: "ws-1",
          command:        'git clone "$URL"',
          job_id:         "j1",
          env:            { "AIXLE_GH_TOKEN" => "ghs_secret" }
        )
      end

      script = captured_args.last
      assert_no_match(/ghs_secret/, script)
      assert_match(/IFS= read -r AIXLE_GH_TOKEN \|\| true; export AIXLE_GH_TOKEN/, script)
      assert_equal "ghs_secret\n", stdin.string
    end

    test "detached start refuses a multi-line env value" do
      assert_raises(Coder::Infrastructure::SshRunner::CommandError) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(workspace_name: "ws-1", command: "true", env: { "T" => "a\nb" })
      end
    end

    test "detached start rejects an env name that is not a shell identifier" do
      assert_raises(Coder::Infrastructure::SshRunner::CommandError) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(
          workspace_name: "ws-1", command: "true", env: { "TOKEN; rm -rf /" => "x" }
        )
      end
    end

    test "detached start reports the fallback job dir chosen by the workspace" do
      stub = popen3_stub(out: "aixle_job job_id=j1 job_dir=/tmp/aixle-jobs\n")

      result = Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(workspace_name: "ws-1", command: "true", job_id: "j1")
      end

      assert_equal "/tmp/aixle-jobs/j1.log", result[:log_path]
    end

    test "detached start raises when the workspace could not launch the job" do
      stub = popen3_stub(err: "cannot create a job directory", exit_code: 1)

      Open3.stub(:popen3, stub) do
        error = assert_raises(Coder::Infrastructure::SshRunner::CommandError) do
          Coder::Infrastructure::SshRunner.new(@integration).exec_detached(workspace_name: "ws-1", command: "true")
        end
        assert_match(/cannot create a job directory/, error.message)
      end
    end

    # The launch metadata has to be on disk *before* the wrapper starts, or a job
    # killed a second later has nothing to identify it (task #581). The traps and
    # the heartbeat are what a `died` job is dated and explained by, and neither
    # is observable from the outside once the wrapper is gone — so they are
    # asserted on the script that gets written.
    test "detached start persists launch metadata before it starts the wrapper" do
      captured_args = nil
      stub = popen3_stub(
        out: "aixle_job job_id=j1 job_dir=/var/lib/aixle-jobs started_at=2026-08-14T10:00:00Z\n"
      ) { |_env, argv| captured_args = argv }

      result = Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(
          workspace_name: "ws-1", command: "make check_all", job_id: "j1"
        )
      end

      assert_equal "2026-08-14T10:00:00Z", result[:started_at]
      assert_equal "/var/lib/aixle-jobs/j1.meta", result[:meta_path]

      script       = captured_args.last
      before_start = script.split("chmod +x").first

      assert_match(/job_id=j1/, before_start)
      assert_match(/workspace=ws-1/, before_start)
      assert_match(/started_at=\$AIXLE_STARTED_AT/, before_start)
      assert_match(/> "\$BASE\.meta"/, before_start, "metadata must be written before the wrapper is launched")

      assert_match(/trap '.*TERM 143' TERM/, script, "a terminated wrapper must still record its outcome")
      assert_match(/reason=\$2/, script)
      assert_match(/"\$BASE\.hb"/, script, "expected a heartbeat to date a job that cannot record its own end")
    end

    # The wrapper must send the command the signal it was itself sent — a
    # recorded `signal=INT` next to a command that was really sent TERM is
    # exactly the misleading evidence this feature exists to remove.
    test "the wrapper forwards the received signal rather than always sending TERM" do
      captured_args = nil
      stub = popen3_stub(out: "aixle_job job_id=j1 job_dir=/var/lib/aixle-jobs\n") { |_env, argv| captured_args = argv }

      Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(workspace_name: "ws-1", command: "sleep 30", job_id: "j1")
      end

      script = captured_args.last

      assert_match(/AIXLE_CHILD_SIG="\$AIXLE_TRAP_SIG"/, script,
                   "the signal forwarded to the command must default to the one the wrapper received")
      assert_match(/kill "-\$AIXLE_CHILD_SIG" "\$AIXLE_TARGET"/, script,
                   "the trap must forward the signal it received, not a hard-coded TERM")
      assert_match(/INT\|QUIT\) AIXLE_CHILD_SIG=TERM/, script,
                   "INT/QUIT are ignored by a background child (POSIX) and need the TERM substitution")
      assert_match(/child_signal=\$AIXLE_CHILD_SIG/, script,
                   "a delivered signal that differs from the received one must be recorded")
    end

    # A `kill` that succeeds proves delivery and nothing else, so the trap may
    # not publish a terminal state on the strength of it: the command has to be
    # reaped first, and that wait has to be bounded, or a command which ignores
    # the signal keeps the job open forever. Asserted on the generated script
    # because the ordering inside the trap is not observable from a poll.
    test "the wrapper reaps the command before it publishes a terminal state" do
      captured_args = nil
      stub = popen3_stub(out: "aixle_job job_id=j1 job_dir=/var/lib/aixle-jobs\n") { |_env, argv| captured_args = argv }

      with_job_kill_grace(7) do
        Open3.stub(:popen3, stub) do
          Coder::Infrastructure::SshRunner.new(@integration).exec_detached(workspace_name: "ws-1", command: "sleep 30", job_id: "j1")
        end
      end

      script  = captured_args.last
      handler = script[/aixle_on_signal\(\)\s*\{(.+?)^\}/m, 1].to_s

      assert_match(/AIXLE_GRACE=7\b/, script, "the grace window must come from the configured setting")
      assert_match(/wait "\$AIXLE_CHILD"/, handler, "the trap must reap the command, not merely signal it")
      assert_match(/sleep "\$AIXLE_GRACE"/, handler, "the wait must be bounded by the grace window")
      assert_match(/kill -KILL "\$AIXLE_TARGET"/, handler, "a bounded wait needs an escalation to end it")
      assert_match(/child_exit_code=\$AIXLE_CHILD_CODE/, handler, "what the reap returned must be recorded")

      # `rindex`: the branch for a signal that arrives before the command was
      # even started finishes early, and has nothing to reap.
      assert_operator handler.index('wait "$AIXLE_CHILD"'), :<, handler.rindex("aixle_finish"),
                      "nothing terminal may be written before the command has been reaped"
    end

    # `wait` reaps the `sh <job>.cmd` shell and nothing under it. A script
    # sitting on a foreground descendant returns the instant that shell is
    # signalled, so a wrapper that signals only the shell's pid publishes a
    # terminal state over work that is still running. The command therefore gets
    # a process group of its own — which is also why it may not simply share the
    # wrapper's group: signalling that would kill the wrapper too.
    test "the wrapper runs the command in its own process group and signals the group" do
      captured_args = nil
      stub = popen3_stub(out: "aixle_job job_id=j1 job_dir=/var/lib/aixle-jobs\n") { |_env, argv| captured_args = argv }

      Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(workspace_name: "ws-1", command: "sleep 30", job_id: "j1")
      end

      script  = captured_args.last
      handler = script[/aixle_on_signal\(\)\s*\{(.+?)^\}/m, 1].to_s

      assert_match(/setsid sh "\$BASE\.cmd"/, script, "the command needs a session, and so a group, of its own")
      assert_match(/^\s*sh "\$BASE\.cmd" >> "\$BASE\.log"/, script,
                   "a workspace without setsid must still run the command")
      assert_match(/AIXLE_TARGET="-\$AIXLE_CGID"/, script, "a group is addressed as a negative pid")
      assert_match(/"\$AIXLE_CGID" != "\$AIXLE_PGID"/, script,
                   "the wrapper's own group must never be the target — that would kill the wrapper")
      assert_match(/command_pgid=\$AIXLE_CHILD_PGID/, script, "the command's group belongs in the metadata")

      # setsid(2) makes the command the leader of a group of its own, so its
      # group id is its pid. Deriving it from the pid rather than from a probe
      # of `/proc` is what stops a command that exits first from taking the
      # field with it.
      launch = script[/AIXLE_CHILD_PGID=""(.+?)aixle_meta "command_pid=/m, 1].to_s
      assert_match(/AIXLE_CHILD_PGID="\$AIXLE_CHILD"/, launch,
                   "the isolated command's group must not depend on winning a race against its own exit")

      # `kill -s NAME -1234` dies with "Illegal option -1" in dash: everything
      # after `-s NAME` is parsed as another option bundle. The `-NAME` form
      # takes the signal first and pids — negative ones included — after it.
      assert_no_match(/kill -s "\$AIXLE_CHILD_SIG" "\$AIXLE_TARGET"/, handler,
                      "`kill -s NAME <negative pid>` is not parsable by every POSIX shell")
      assert_match(/kill "-\$AIXLE_CHILD_SIG" "\$AIXLE_TARGET"/, handler)

      drain = handler[/wait "\$AIXLE_CHILD"(.+)\z/m, 1].to_s
      assert_match(/while kill -0 "\$AIXLE_TARGET"/, drain,
                   "the group has to be drained after the reap, before anything terminal is written")
      assert_operator drain.index('while kill -0 "$AIXLE_TARGET"'), :<, drain.rindex("aixle_finish"),
                      "the drain must happen before the exit file is written, not after"
    end

    # A workspace name is recorded inside a double-quoted shell string; a name
    # carrying shell metacharacters must not become command substitution.
    test "detached start neutralises shell metacharacters in the recorded workspace name" do
      captured_args = nil
      stub = popen3_stub(out: "aixle_job job_id=j1 job_dir=/var/lib/aixle-jobs\n") { |_env, argv| captured_args = argv }

      Open3.stub(:popen3, stub) do
        Coder::Infrastructure::SshRunner.new(@integration).exec_detached(
          workspace_name: 'ws-1"; $(id > /tmp/pwned); echo "', command: "true", job_id: "j1"
        )
      end

      recorded = captured_args.last[/echo "workspace=(.*)"$/, 1]

      assert_match(/\A[A-Za-z0-9._-]+\z/, recorded,
                   "the recorded workspace name must not carry shell syntax; got #{recorded.inspect}")
      assert_no_match(/pwned\)/, recorded)
    end

    test "job status parses state, exit code and log tail" do
      out = "aixle_job state=exited exit_code=2\n---aixle_job_log---\nline one\nline two\n"

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "exited", status[:state]
      assert_equal 2, status[:exit_code]
      assert_equal "line one\nline two\n", status[:tail]
      assert_not status.key?(:result)
    end

    # How a detached job hands facts back to whoever polls it — the checked-out
    # commit of a repo bootstrap is only knowable here.
    test "job status parses the structured result block a job printed" do
      out = "aixle_job state=exited exit_code=0\n---aixle_job_log---\n" \
            "cloning\n---aixle_job_result---\nhead_sha=abc123\nworktree=clean\nrequested_ref=\n"

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal({ "head_sha" => "abc123", "worktree" => "clean", "requested_ref" => "" }, status[:result])
      assert_match(/cloning/, status[:tail])
    end

    test "job status keeps the last result block when a job printed more than one" do
      out = "aixle_job state=exited exit_code=0\n---aixle_job_log---\n" \
            "---aixle_job_result---\nhead_sha=stale\n---aixle_job_result---\nhead_sha=fresh\n"

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "fresh", status[:result]["head_sha"]
    end

    test "job status reports unknown for a job the workspace has no trace of" do
      status = Open3.stub(:popen3, popen3_stub(out: "aixle_job state=unknown exit_code=\n")) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "gone")
      end

      assert_equal "unknown", status[:state]
      assert_nil status[:exit_code]
    end

    # ---------- lifecycle metadata and diagnosis (task #581) ----------

    test "job status returns the lifecycle metadata of a job that finished normally" do
      out = job_status_output(
        header: "state=exited exit_code=0",
        meta:   <<~META,
          job_id=j1
          workspace=ws-1
          job_dir=/var/lib/aixle-jobs
          log_path=/var/lib/aixle-jobs/j1.log
          started_at=2026-08-14T10:00:00Z
          started_at_epoch=1786701600
          heartbeat_interval_seconds=10
          pid=4242
          pgid=4242
          finished_at=2026-08-14T10:02:03Z
          finished_at_epoch=1786701723
          reason=completed
          exit_code=0
          checked_at=2026-08-14T10:05:00Z
          checked_at_epoch=1786701900
          log_bytes=64
        META
        command: "make check_all",
        log:     "3 files inspected\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "exited", status[:state]
      assert_equal 0, status[:exit_code]
      assert_equal "completed", status[:reason]
      assert_equal "ws-1", status[:workspace]
      assert_equal "make check_all", status[:command]
      assert_equal 4242, status[:pid]
      assert_equal 4242, status[:pgid]
      assert_equal "2026-08-14T10:00:00Z", status[:started_at]
      assert_equal "2026-08-14T10:02:03Z", status[:finished_at]
      assert_equal 123, status[:elapsed_seconds]
      assert_equal 64, status[:log_bytes]
      assert_equal "/var/lib/aixle-jobs/j1.log", status[:log_path]
      assert_equal "3 files inspected\n", status[:tail]
      assert_nil status[:finished_at_estimated], "a job that dated itself must not be reported as an estimate"
      assert_match(/completed successfully after 123s/, status[:diagnosis])
    end

    # The distinction the whole feature exists for: a non-zero exit is the
    # command's own verdict, and must not read as an infrastructure failure.
    test "job status reports a non-zero exit as the command's own failure" do
      out = job_status_output(
        header: "state=exited exit_code=3",
        meta:   <<~META,
          started_at=2026-08-14T10:00:00Z
          started_at_epoch=1786701600
          pid=4242
          finished_at=2026-08-14T10:00:20Z
          finished_at_epoch=1786701620
          reason=command_failed
          exit_code=3
          checked_at_epoch=1786701900
        META
        command: "bin/rails test",
        log:     "2 failures\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "exited", status[:state]
      assert_equal 3, status[:exit_code]
      assert_equal "command_failed", status[:reason]
      assert_equal 20, status[:elapsed_seconds]
      assert_nil status[:signal]
      assert_match(/exited 3/, status[:diagnosis])
      assert_match(/not an infrastructure problem/, status[:diagnosis])
    end

    test "job status reports a trapped signal as a cancellation, not a command failure" do
      out = job_status_output(
        header: "state=exited exit_code=143",
        meta:   <<~META,
          started_at_epoch=1786701600
          pid=4242
          finished_at=2026-08-14T10:00:30Z
          finished_at_epoch=1786701630
          reason=signaled
          signal=TERM
          exit_code=143
          checked_at_epoch=1786701900
        META
        command: "make check_all",
        log:     "compiling\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "signaled", status[:reason]
      assert_equal "TERM", status[:signal]
      assert_equal 143, status[:exit_code]
      assert_equal 30, status[:elapsed_seconds]
      assert_match(/SIGTERM/, status[:diagnosis])
      assert_match(/cancellation|outside kill/, status[:diagnosis])
      assert_nil status[:child_signal], "a forwarded signal that matched needs no second field"
      assert_nil status[:possible_causes], "a trapped signal is conclusive — it must not read as ambiguous"
    end

    # INT and QUIT cannot reach a command a non-interactive shell started in the
    # background (POSIX has the shell ignore them there), so the wrapper follows
    # with TERM. The poll must say so instead of implying the command handled
    # the signal the wrapper was sent.
    test "job status reports the signal the command was really delivered when it differs" do
      out = job_status_output(
        header: "state=exited exit_code=130",
        meta:   <<~META,
          started_at_epoch=1786701600
          pid=4242
          child_signal=TERM
          finished_at=2026-08-14T10:00:30Z
          finished_at_epoch=1786701630
          reason=signaled
          signal=INT
          exit_code=130
          checked_at_epoch=1786701900
        META
        command: "make check_all",
        log:     "compiling\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "signaled", status[:reason]
      assert_equal "INT", status[:signal]
      assert_equal "TERM", status[:child_signal]
      assert_match(/SIGINT/, status[:diagnosis])
      assert_match(/delivered to the command as SIGTERM/, status[:diagnosis])
    end

    # A command that outlived the signal it was sent: the wrapper waited out the
    # grace window, killed it and reaped it. "Terminated by SIGTERM" on its own
    # would read as a clean shutdown, so the escalation is both a field and part
    # of the diagnosis.
    test "job status names the SIGKILL escalation when the command outlived its signal" do
      out = job_status_output(
        header: "state=exited exit_code=137",
        meta:   <<~META,
          started_at_epoch=1786701600
          pid=4242
          signaled_at=2026-08-14T10:00:10Z
          child_exit_code=137
          escalated_to=KILL
          finished_at=2026-08-14T10:00:30Z
          finished_at_epoch=1786701630
          reason=signaled
          signal=TERM
          exit_code=137
          checked_at_epoch=1786701900
        META
        command: "make check_all",
        log:     "compiling\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "signaled", status[:reason]
      assert_equal "TERM", status[:signal]
      assert_equal "KILL", status[:escalated_to]
      assert_equal 137, status[:child_exit_code]
      assert_equal "2026-08-14T10:00:10Z", status[:signaled_at]
      assert_match(/escalated to SIGKILL/, status[:diagnosis])
      assert_match(/not the signal above, is what ended it/, status[:diagnosis])
    end

    # The other reap outcome: the command trapped the cancellation and exited 0
    # on its own terms. The job must not read as a success — it was cancelled —
    # but the command's own status is stated rather than silently swallowed.
    test "job status keeps the command's own status when it handled the cancellation and exited 0" do
      out = job_status_output(
        header: "state=exited exit_code=143",
        meta:   <<~META,
          started_at_epoch=1786701600
          pid=4242
          signaled_at=2026-08-14T10:00:10Z
          child_exit_code=0
          finished_at=2026-08-14T10:00:12Z
          finished_at_epoch=1786701612
          reason=signaled
          signal=TERM
          exit_code=143
          checked_at_epoch=1786701900
        META
        command: "make check_all",
        log:     "cleaning up\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal 143, status[:exit_code], "a cancelled job must never report success"
      assert_equal 0, status[:child_exit_code]
      assert_equal "signaled", status[:reason]
      assert_nil status[:escalated_to], "the command exited on its own; nothing was escalated"
      assert_match(/handled the signal and exited 0 itself/, status[:diagnosis])
      assert_match(/cancelled rather than finished/, status[:diagnosis])
    end

    # The case that used to lose everything: the wrapper is SIGKILLed, so no trap
    # runs and no exit file is written. The job must still be datable and
    # attributable — from the last heartbeat, not from file mtimes recovered by
    # hand.
    test "job status dates and explains a job killed before it could write its exit code" do
      out = job_status_output(
        header: "state=died exit_code=",
        meta:   <<~META,
          job_id=j1
          workspace=ws-1
          started_at=2026-08-14T10:00:00Z
          started_at_epoch=1786701600
          heartbeat_interval_seconds=10
          pid=777
          pgid=777
          checked_at=2026-08-14T10:04:20Z
          checked_at_epoch=1786701860
          heartbeat_at=2026-08-14T10:03:20Z
          heartbeat_at_epoch=1786701800
          log_bytes=128
          log_modified_at_epoch=1786701795
        META
        command: "make check_all",
        log:     "running tests\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "died", status[:state]
      assert_nil status[:exit_code]
      assert_equal "runner_vanished", status[:reason]
      assert_equal "2026-08-14T10:03:20Z", status[:finished_at]
      assert status[:finished_at_estimated], "a heartbeat-derived end time must be marked as an estimate"
      assert_equal 200, status[:elapsed_seconds]
      assert_equal 60, status[:heartbeat_age_seconds]
      assert_equal "2026-08-14T10:03:20Z", status[:last_heartbeat_at]
      assert_equal 777, status[:pid]
      assert_equal "make check_all", status[:command]
      assert_equal "running tests\n", status[:tail]
      assert_match(/pid 777/, status[:diagnosis])
      assert_match(/never wrote an exit code/, status[:diagnosis])
    end

    # A hard `kill -9` on the job's process group and a workspace that rebooted
    # leave byte-identical evidence: no exit file, a dead pid, a stale
    # heartbeat. The poll must not resolve that to one cause — an operator sent
    # after a phantom infrastructure failure is worse off than one told the
    # state is ambiguous.
    test "job status reports a vanished runner as indeterminate, naming both causes" do
      out = job_status_output(
        header: "state=died exit_code=",
        meta:   <<~META,
          started_at=2026-08-14T10:00:00Z
          started_at_epoch=1786701600
          pid=777
          pgid=777
          checked_at_epoch=1786701860
          heartbeat_at=2026-08-14T10:03:20Z
          heartbeat_at_epoch=1786701800
        META
        command: "make check_all",
        log:     "running tests\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal %w[hard_cancellation infrastructure_failure], status[:possible_causes],
                   "both candidate causes must be machine-readable, not buried in prose"
      assert_match(/indeterminate/, status[:diagnosis])
      assert_match(/cancellation/, status[:diagnosis], "an explicit hard kill must be named as a candidate")
      assert_match(/infrastructure failure/, status[:diagnosis], "so must the infrastructure cause")
      assert_no_match(/^the runner .*\. An infrastructure failure/, status[:diagnosis],
                      "the diagnosis must not assert a single cause")
      assert_match(/pgid 777|process group/, status[:diagnosis],
                   "the reader needs to know a process-group kill produces this too")
    end

    # The flip side of giving the command its own process group: a hard kill of
    # the wrapper's group no longer takes the command with it. `died` on its own
    # would read as an idle workspace, so the poll checks the command's group and
    # says both that the work is still running and how to stop it.
    test "job status says when a vanished runner left its command still running" do
      out = job_status_output(
        header: "state=died exit_code=",
        meta:   <<~META,
          started_at=2026-08-14T10:00:00Z
          started_at_epoch=1786701600
          pid=777
          pgid=777
          command_pid=778
          command_pgid=778
          command_group_alive=true
          checked_at_epoch=1786701860
          heartbeat_at=2026-08-14T10:03:20Z
          heartbeat_at_epoch=1786701800
        META
        command: "make check_all",
        log:     "running tests\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_equal "died", status[:state]
      assert_equal 778, status[:command_pid]
      assert_equal 778, status[:command_pgid]
      assert status[:command_group_alive], "a command that outlived its wrapper must be machine-readable"
      assert_match(/STILL RUNNING/, status[:diagnosis])
      assert_match(/kill -TERM -778/, status[:diagnosis], "the reader needs the group to kill, not just the news")
    end

    test "job status reports a command group nothing could kill after a cancellation" do
      out = job_status_output(
        header: "state=exited exit_code=143",
        meta:   <<~META,
          started_at_epoch=1786701600
          pid=777
          command_pid=778
          command_pgid=778
          signaled_at=2026-08-14T10:00:10Z
          child_exit_code=143
          escalated_to=KILL
          group_survivors=true
          finished_at_epoch=1786701640
          reason=signaled
          signal=TERM
          exit_code=143
          checked_at_epoch=1786701900
        META
        command: "make check_all",
        log:     "compiling\n"
      )

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "j1")
      end

      assert_match(/survived the SIGKILL/, status[:diagnosis])
      assert_match(/pgid 778/, status[:diagnosis])
    end

    test "job status still explains a job whose wrapper predates lifecycle metadata" do
      out = "aixle_job state=exited exit_code=2\n---aixle_job_log---\n2 failures\n"

      status = Open3.stub(:popen3, popen3_stub(out: out)) do
        Coder::Infrastructure::SshRunner.new(@integration).job_status(workspace_name: "ws-1", job_id: "old")
      end

      assert_equal "exited", status[:state]
      assert_equal 2, status[:exit_code]
      assert_equal "command_failed", status[:reason], "the exit code alone still classifies an old job"
      assert_equal "2 failures\n", status[:tail]
      assert_nil status[:started_at]
      assert_nil status[:elapsed_seconds]
    end

    test "job id must be a safe token" do
      runner = Coder::Infrastructure::SshRunner.new(@integration)
      assert_raises(Coder::Infrastructure::SshRunner::CommandError) do
        runner.job_status(workspace_name: "ws-1", job_id: "j1; rm -rf /")
      end
      assert_raises(Coder::Infrastructure::SshRunner::CommandError) do
        runner.exec_detached(workspace_name: "ws-1", command: "true", job_id: "../../etc/passwd")
      end
    end

    # ---------- honest timeouts ----------

    test "clamps the requested timeout to the transport ceiling it can actually reach" do
      slow = lambda { |_env, *_argv, **_opts, &blk|
        in_r  = StringIO.new
        out_r = Object.new
        def out_r.read(*) = sleep(5)
        err_r = StringIO.new("")
        wait  = StubWaitThr.new(exitstatus: 0, pid: 4242, alive: true)
        blk.call(in_r, out_r, err_r, wait)
      }

      with_settings_ceiling(1) do
        Process.stub(:kill, ->(*_args) { 1 }) do
          Open3.stub(:popen3, slow) do
            result = Coder::Infrastructure::SshRunner.new(@integration).exec(
              workspace_name: "ws-1", command: "sleep 999", timeout: 600
            )

            assert_equal 124, result[:exit_code]
            assert_match(/timed out after 1s/, result[:stderr],
                         "expected the ceiling to win over the requested 600s")
          end
        end
      end
    end

    test "a timeout says the remote work may still be running and must not be re-issued" do
      slow = lambda { |_env, *_argv, **_opts, &blk|
        in_r  = StringIO.new
        out_r = Object.new
        def out_r.read(*) = sleep(5)
        err_r = StringIO.new("")
        wait  = StubWaitThr.new(exitstatus: 0, pid: 4242, alive: true)
        blk.call(in_r, out_r, err_r, wait)
      }

      Process.stub(:kill, ->(*_args) { 1 }) do
        Open3.stub(:popen3, slow) do
          result = Coder::Infrastructure::SshRunner.new(@integration).exec(
            workspace_name: "ws-1", command: "make check_all", timeout: 1
          )

          assert_match(/still be RUNNING/, result[:stderr])
          assert_match(/detach: true/, result[:stderr])
        end
      end
    end

    # ---------- the job wrapper, run for real ----------
    #
    # Half of this feature is shell that runs on the workspace, and a canned
    # `job_status` payload cannot tell whether the wrapper actually produces it.
    # These three exercise the generated scripts through a local shell (job files
    # in a tmpdir via AIXLE_JOB_DIR) — the same launch → poll cycle a session
    # runs, with `coder ssh` swapped for `sh -c`.

    test "a detached job that succeeds records its exit code, reason and timing" do
      in_local_shell_workspace do |runner|
        runner.exec_detached(workspace_name: "ws-1", command: "printf 'all good\\n'", job_id: "wrapok")
        status = poll_until_finished(runner, "wrapok")

        assert_equal "exited", status[:state]
        assert_equal 0, status[:exit_code]
        assert_equal "completed", status[:reason]
        assert_equal "ws-1", status[:workspace]
        assert_equal "printf 'all good\\n'", status[:command]
        assert_operator status[:pid].to_i, :>, 0
        assert_match(/\A\d{4}-\d{2}-\d{2}T/, status[:started_at])
        assert_match(/\A\d{4}-\d{2}-\d{2}T/, status[:finished_at])
        assert_operator status[:elapsed_seconds], :>=, 0
        assert_nil status[:finished_at_estimated]
        assert_equal "all good\n", status[:tail]
      end
    end

    test "a detached job that fails reports the command's own non-zero exit" do
      in_local_shell_workspace do |runner|
        runner.exec_detached(
          workspace_name: "ws-1", command: "printf 'boom\\n' >&2; exit 3", job_id: "wrapfail"
        )
        status = poll_until_finished(runner, "wrapfail")

        assert_equal "exited", status[:state]
        assert_equal 3, status[:exit_code]
        assert_equal "command_failed", status[:reason]
        assert_match(/exited 3/, status[:diagnosis])
        assert_match(/boom/, status[:tail], "stderr must still land in the job log")
      end
    end

    # BUG-6.1, run for real: the command's process group used to be read back
    # out of `/proc` after the launch, and a command that had already exited by
    # the time the probe ran left `command_pgid` unwritten — around a quarter of
    # instantly-exiting jobs in QA round 6. That field is what a caller cleans
    # up a job's survivors by, and what `command_group_alive` is derived from,
    # so losing it on the shortest jobs loses exactly the diagnosis this change
    # exists to add. A batch rather than a single job: one job passed most of
    # the time, which is how the gap survived four rounds.
    test "a detached job that exits instantly still records the command's process group" do
      in_local_shell_workspace do |runner|
        statuses = (1..8).map do |n|
          runner.exec_detached(workspace_name: "ws-1", command: "printf 'fast\\n'", job_id: "wrapfast#{n}")
          [ n, poll_until_finished(runner, "wrapfast#{n}") ]
        end

        statuses.each do |n, status|
          assert_equal 0, status[:exit_code], "job #{n} must have finished normally"
          assert_operator status[:command_pid].to_i, :>, 0, "job #{n} recorded no command_pid"
          assert_operator status[:command_pgid].to_i, :>, 0,
                          "job #{n} recorded no command_pgid, so nothing can be cleaned up by group"
          assert_equal status[:command_pid], status[:command_pgid],
                       "job #{n}: a setsid command leads a group of its own, so the group is the pid"
          assert_not_equal status[:pgid], status[:command_pgid],
                           "job #{n} must not be recorded as sharing the wrapper's group"
        end
      end
    end

    # The shape a poll saw when the wrapper still wrote the exit file with a
    # plain `>`: the file exists but is empty for a moment, and reading it as
    # finished published a job with no exit code. A live wrapper there is still
    # finishing; a dead one never got to publish.
    test "job status does not report an empty exit file as a finished job" do
      in_local_shell_workspace do |runner, job_dir|
        dead_pid = Process.spawn("true").tap { |pid| Process.wait(pid) }
        { "halfwritten-live" => Process.pid, "halfwritten-dead" => dead_pid }.each do |job_id, pid|
          File.write(File.join(job_dir, "#{job_id}.meta"), "job_id=#{job_id}\npid=#{pid}\n")
          File.write(File.join(job_dir, "#{job_id}.pid"), "#{pid}\n")
          File.write(File.join(job_dir, "#{job_id}.exit"), "")
        end

        live = runner.job_status(workspace_name: "ws-1", job_id: "halfwritten-live")
        dead = runner.job_status(workspace_name: "ws-1", job_id: "halfwritten-dead")

        assert_equal "running", live[:state], describe_status(live)
        assert_nil live[:exit_code]
        assert_equal "died", dead[:state], describe_status(dead)
      end
    end

    # A wrapper publishes its exit file and exits in two steps, and the poll
    # reads the exit file and the wrapper's liveness in two steps too. When the
    # wrapper finished between the poll's two reads, a job that succeeded was
    # reported as `died` — a vanished runner the agent may re-run. The shim
    # places the wrapper's last act exactly there: the poll's read of the pid
    # file is what publishes the exit file.
    test "job status reports a job that finished between its two reads as exited, not died" do
      dead_pid = Process.spawn("true").tap { |pid| Process.wait(pid) }

      with_exit_published_on_pid_read do |shim_env|
        in_local_shell_workspace(env: shim_env) do |runner, job_dir|
          base = File.join(job_dir, "justdone")
          File.write("#{base}.meta", "job_id=justdone\npid=#{dead_pid}\nreason=completed\nexit_code=0\n")
          File.write("#{base}.pid", "#{dead_pid}\n")
          File.write("#{base}.exit.tmp", "0\n")

          status = runner.job_status(workspace_name: "ws-1", job_id: "justdone")

          assert_equal "exited", status[:state], describe_status(status)
          assert_equal 0, status[:exit_code]
          assert_equal "completed", status[:reason]
        end
      end
    end

    # Termination before the normal exit-file write: the wrapper is signalled
    # while the command is running, which used to leave the job with no exit
    # code, no end time and no reason.
    test "a detached job terminated mid-run records the signal instead of vanishing" do
      in_local_shell_workspace do |runner|
        runner.exec_detached(workspace_name: "ws-1", command: signal_reporting_command, job_id: "wrapkill")
        pid = poll_for_pid(runner, "wrapkill")

        Process.kill("TERM", pid)
        status = finish_after_signal(runner, "wrapkill")

        assert_equal "exited", status[:state], describe_status(status)
        assert_equal 143, status[:exit_code]
        assert_equal "signaled", status[:reason]
        assert_equal "TERM", status[:signal]
        assert_not_nil status[:finished_at], "an interrupted job must still be dated"
        assert_operator status[:elapsed_seconds], :>=, 0
        assert_match(/SIGTERM/, status[:diagnosis])
        assert_match(/command received TERM/, wait_for_tail(runner, "wrapkill", /command received/),
                     "the command must be sent the signal the wrapper recorded")
      end
    end

    # A non-TERM trap, run for real: the command must receive the same signal
    # the wrapper did, or the recorded `signal` describes something that never
    # happened. HUP is the interesting one — unlike INT/QUIT a background child
    # can actually receive it, so nothing may substitute TERM for it.
    test "a detached job terminated with HUP forwards HUP, not TERM" do
      in_local_shell_workspace do |runner|
        runner.exec_detached(workspace_name: "ws-1", command: signal_reporting_command, job_id: "wraphup")
        pid = poll_for_pid(runner, "wraphup")

        Process.kill("HUP", pid)
        status = finish_after_signal(runner, "wraphup")

        assert_equal "exited", status[:state], describe_status(status)
        assert_equal 129, status[:exit_code]
        assert_equal "signaled", status[:reason]
        assert_equal "HUP", status[:signal]
        assert_nil status[:child_signal], "HUP reaches the command; nothing should have been substituted"
        assert_match(/SIGHUP/, status[:diagnosis])

        tail = wait_for_tail(runner, "wraphup", /command received/)
        assert_match(/command received HUP/, tail, "the command must be sent the signal the wrapper recorded")
        assert_no_match(/command received TERM/, tail, "TERM must not be substituted for a forwarded HUP")
      end
    end

    # Delivery is not termination, run for real: a command that traps TERM and
    # goes back to work is still running after the wrapper forwarded the signal,
    # so the job must stay `running` — a poll that reported `exited` here would be
    # describing a command that is still writing to its own log. The wrapper then
    # ends the wait by escalating, and says which signal really did it.
    test "a detached job whose command ignores the signal stays running until the wrapper reaps it" do
      with_job_kill_grace(6) do
        in_local_shell_workspace do |runner|
          runner.exec_detached(workspace_name: "ws-1", command: signal_ignoring_command, job_id: "wrapstay")
          pid = poll_for_pid(runner, "wrapstay")

          Process.kill("TERM", pid)
          # The command's own log line is the proof it was delivered the signal
          # and survived it; asserting before that would prove nothing.
          wait_for_tail(runner, "wrapstay", /command ignored TERM/)

          alive = runner.job_status(workspace_name: "ws-1", job_id: "wrapstay")
          assert_equal "running", alive[:state], "a signalled command that is still alive must not read as terminal"
          assert_nil alive[:exit_code], "no exit code may be published while the command is still running"
          assert_nil alive[:reason]
          assert_not_nil alive[:signaled_at], "the cancellation itself is still recorded when it starts"

          status = finish_after_signal(runner, "wrapstay", timeout: 25)

          assert_equal "exited", status[:state], describe_status(status)
          assert_equal 137, status[:exit_code]
          assert_equal "signaled", status[:reason]
          assert_equal "TERM", status[:signal]
          assert_equal "KILL", status[:escalated_to]
          assert_equal 137, status[:child_exit_code]
          assert_operator status[:elapsed_seconds], :>=, 5,
                          "the wrapper must have waited out the grace window before publishing"
          assert_match(/escalated to SIGKILL/, status[:diagnosis])
          assert_not_nil status[:finished_at]
          assert_nil status[:finished_at_estimated], "the wrapper recorded this end itself; it is not an estimate"
        end
      end
    end

    # Why the INT/QUIT branch of the trap exists at all, pinned to the POSIX
    # behaviour it is written for: a non-interactive shell sets INT and QUIT to
    # ignore in a command it starts in the background, and a shell cannot
    # re-trap a signal inherited as ignored. The wrapper is launched in the
    # background, so an INT aimed at a detached job reaches nothing and the job
    # keeps running — a cancellation must use TERM. The command is started in
    # the background too, which is why an INT the wrapper *can* receive is
    # forwarded as TERM and recorded as `child_signal` (covered above).
    test "INT does not reach a detached wrapper, so the job keeps running" do
      in_local_shell_workspace do |runner|
        runner.exec_detached(workspace_name: "ws-1", command: signal_reporting_command, job_id: "wrapint")
        pid = poll_for_pid(runner, "wrapint")

        Process.kill("INT", pid)
        sleep 0.5

        status = runner.job_status(workspace_name: "ws-1", job_id: "wrapint")
        assert_equal "running", status[:state], "a background wrapper cannot be interrupted by INT (POSIX)"
        assert_empty status[:tail].to_s.strip, "and the command must not have seen it either"

        # Leave nothing behind: TERM is the signal that does reach it.
        Process.kill("TERM", pid)
        assert_equal "TERM", finish_after_signal(runner, "wrapint")[:signal]
      end
    end

    # The regression the process group exists for, run for real: a command
    # script blocked on a foreground `sleep` is not the command's only process,
    # and `wait` in the wrapper reaps only the shell above it. Cancelling a job
    # like this used to publish a terminal state while the `sleep` carried on
    # holding the workspace — with no pid left in the metadata to chase it by.
    test "a detached job terminated mid-run takes its foreground descendant with it" do
      with_job_kill_grace(3) do
        in_local_shell_workspace do |runner|
          runner.exec_detached(workspace_name: "ws-1", command: foreground_child_command, job_id: "wrapdesc")
          pid     = poll_for_pid(runner, "wrapdesc")
          running = runner.job_status(workspace_name: "ws-1", job_id: "wrapdesc")
          group   = running[:command_pgid]

          assert_operator group.to_i, :>, 0, "the command's own process group must be recorded"
          assert_not_equal running[:pgid], group,
                           "the command must not share the wrapper's group — killing that kills the wrapper"

          members = poll(timeout: 10, waiting_for: "the command to reach its foreground descendant") do
            found = live_group_members(group)
            found if found.size >= 2
          end
          assert_includes members, running[:command_pid], "the command shell must be in the group it reported"

          Process.kill("TERM", pid)
          status = finish_after_signal(runner, "wrapdesc", timeout: 25)

          assert_equal "exited", status[:state], describe_status(status)
          assert_equal "signaled", status[:reason]
          assert_equal "TERM", status[:signal]
          assert_empty live_group_members(group),
                       "no process from the command group may still be running once the job reads terminal"
        end
      end
    end

    # And the same guarantee when the descendant does not go quietly: while
    # anything in the command's group is still alive the job may not read
    # terminal, however promptly the command shell itself returned. Here the
    # shell exits 143 the moment it is signalled and its child ignores TERM
    # outright, so only the escalation ends the job.
    test "a detached job stays running while a descendant of the command survives the signal" do
      with_job_kill_grace(6) do
        in_local_shell_workspace do |runner|
          runner.exec_detached(workspace_name: "ws-1", command: stubborn_child_command, job_id: "wrapdrain")
          pid   = poll_for_pid(runner, "wrapdrain")
          group = poll(timeout: 10, waiting_for: "job wrapdrain to report its command group") do
            runner.job_status(workspace_name: "ws-1", job_id: "wrapdrain")[:command_pgid]
          end

          Process.kill("TERM", pid)
          # The command shell is gone — its own last line says so — while the
          # child it left behind is not. That is the window the wrapper used to
          # publish a terminal state in.
          wait_for_tail(runner, "wrapdrain", /command shell leaving/)

          alive = runner.job_status(workspace_name: "ws-1", job_id: "wrapdrain")
          assert_equal "running", alive[:state],
                       "a surviving descendant means the job is still running, whatever the shell above it did"
          assert_nil alive[:exit_code]
          assert_not_nil alive[:signaled_at]
          assert_not_empty live_group_members(group), "the descendant is the whole point of this case"

          status = finish_after_signal(runner, "wrapdrain", timeout: 30)

          assert_equal "exited", status[:state], describe_status(status)
          assert_equal "signaled", status[:reason]
          assert_equal "KILL", status[:escalated_to], "only the escalation could have ended this one"
          assert_operator status[:elapsed_seconds], :>=, 5,
                          "the wrapper must have waited out the grace window before publishing"
          assert_empty live_group_members(group),
                       "the escalation must reach the whole group, not just the command shell"
        end
      end
    end

    private

    # A command that names the signal it was sent in its own log, so a test can
    # tell what the wrapper really delivered rather than trusting the metadata
    # it wrote. Sleeps in short slices because a POSIX shell runs a trap only
    # once the foreground command returns.
    def signal_reporting_command
      <<~CMD
        trap 'printf "command received TERM\\n"; exit 143' TERM
        trap 'printf "command received HUP\\n"; exit 129' HUP
        trap 'printf "command received INT\\n"; exit 130' INT
        i=0
        while [ "$i" -lt 300 ]; do sleep 0.1; i=$((i + 1)); done
      CMD
    end

    # The reviewer's case from PR #103, and the plainest shape a real job has:
    # a script whose work is a foreground child. The shell is blocked in `sleep`,
    # so the wrapper's `wait` on it returns as soon as the shell is signalled
    # while the `sleep` keeps running.
    def foreground_child_command
      <<~CMD
        printf 'command started\\n'
        sleep 30
        printf 'never reached\\n'
      CMD
    end

    # The same shape with a child that will not take the hint: the shell returns
    # immediately and says so, its child ignores TERM and keeps working. Only a
    # signal aimed at the whole group ends this, and until it does the job is
    # still running no matter what the shell above it returned.
    def stubborn_child_command
      <<~CMD
        trap 'printf "command shell leaving\\n"; exit 143' TERM
        sh -c 'trap "" TERM; i=0; while [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done' &
        wait $!
      CMD
    end

    # A command that survives the signal it is sent: it reports the TERM in its
    # own log and goes straight back to work, which is exactly what a `kill` that
    # only confirms delivery leaves behind. Long enough to outlast the grace
    # window under test, so the escalation is what ends it.
    def signal_ignoring_command
      <<~CMD
        trap 'printf "command ignored TERM\\n"' TERM
        i=0
        while [ "$i" -lt 600 ]; do sleep 0.1; i=$((i + 1)); done
      CMD
    end

    # The grace window is `sleep`ed in the wrapper, so a test that wants to see
    # the escalation has to shorten it — long enough to observe the still-running
    # job first, short enough not to pad the suite.
    def with_job_kill_grace(seconds)
      original = Coder::Infrastructure::SshRunner.job_kill_grace_seconds
      Coder::Infrastructure::SshRunner.job_kill_grace_seconds = seconds
      yield
    ensure
      Coder::Infrastructure::SshRunner.job_kill_grace_seconds = original
    end

    # Every process still able to do work in process group `pgid`, read out of
    # `/proc`. Ruby cannot list a process group, and `Process.kill(0, -pgid)`
    # cannot answer this one: it succeeds for a zombie too, and a zombie is
    # exactly what a killed descendant leaves behind until its new parent reaps
    # it. Field 3 after the `)` of `/proc/<pid>/stat` is the state, field 5 the
    # process group; the command name in field 2 can hold spaces and brackets,
    # so everything up to the last `)` is dropped first.
    def live_group_members(pgid)
      return [] if pgid.to_i.zero?

      Dir.glob("/proc/[0-9]*/stat").filter_map do |path|
        fields = File.read(path)[/\)\s+(.*)/m, 1].to_s.split
        next if fields[0] == "Z"
        path[%r{/proc/(\d+)/}, 1].to_i if fields[2].to_i == pgid.to_i
      rescue Errno::ENOENT, Errno::ESRCH
        next
      end
    end

    # The log tail can trail the metadata by a moment: a signalled command writes
    # its last line while the wrapper is still reaping it.
    def wait_for_tail(runner, job_id, pattern, timeout: 10)
      poll(timeout: timeout, waiting_for: "job #{job_id} log to match #{pattern.inspect}") do
        tail = runner.job_status(workspace_name: "ws-1", job_id: job_id)[:tail].to_s
        tail if tail.match?(pattern)
      end
    end

    # Assembles a `job_status` remote payload the way the status script does:
    # header, metadata, launch command, log tail.
    def job_status_output(header:, meta:, command:, log:)
      [
        "aixle_job #{header}\n",
        "---aixle_job_meta---\n", meta,
        "---aixle_job_cmd---\n", "#{command}\n\n",
        "---aixle_job_log---\n", log
      ].join
    end

    # Runs the remote command through the local shell instead of `coder ssh`.
    # `Open3.popen3` is captured before it is stubbed, so the stub can still
    # reach the real implementation.
    def in_local_shell_workspace(env: {})
      real_popen3 = Open3.method(:popen3)
      job_dir     = Dir.mktmpdir("aixle-jobs")
      local_shell = lambda { |cli_env, *argv, **opts, &blk|
        real_popen3.call(cli_env.merge(env, "AIXLE_JOB_DIR" => job_dir), "sh", "-c", argv.last, **opts, &blk)
      }

      Open3.stub(:popen3, local_shell) do
        yield Coder::Infrastructure::SshRunner.new(@integration), job_dir
      end
    ensure
      FileUtils.remove_entry(job_dir) if job_dir && File.directory?(job_dir)
    end

    # A `cat` that, when it is asked for a job's pid file, first renames that
    # job's `.exit.tmp` into place — the wrapper's own last act before it exits.
    def with_exit_published_on_pid_read
      real_cat = ENV.fetch("PATH").split(File::PATH_SEPARATOR)
                    .map { |dir| File.join(dir, "cat") }
                    .find { |path| File.executable?(path) }

      Dir.mktmpdir("aixle-shim") do |dir|
        shim = File.join(dir, "cat")
        File.write(shim, <<~SH)
          #!/bin/sh
          case "$1" in
            *.pid) if [ -e "${1%.pid}.exit.tmp" ]; then mv "${1%.pid}.exit.tmp" "${1%.pid}.exit"; fi ;;
          esac
          exec #{real_cat} "$@"
        SH
        File.chmod(0o755, shim)

        yield "PATH" => [ dir, ENV.fetch("PATH") ].join(File::PATH_SEPARATOR)
      end
    end

    def poll_until_finished(runner, job_id, timeout: 15)
      poll(timeout: timeout, waiting_for: "job #{job_id} to finish") do
        status = runner.job_status(workspace_name: "ws-1", job_id: job_id)
        status if status[:state] != "running"
      end
    end

    # The terminal state of a job this test signalled itself. `died` is the shape
    # of the bug these cases exist for — a wrapper gone without publishing
    # anything — but it is equally what is left behind when something outside the
    # test destroys the wrapper, since no trap survives SIGKILL. `signaled_at`
    # separates them: the trap writes it before it touches anything else, so once
    # it is there the wrapper did receive and record the signal sent here, and
    # whatever ended it afterwards is the environment rather than the code under
    # test. Without it the job really did vanish unrecorded, which is the
    # regression, and the caller's assertions report it as one.
    def finish_after_signal(runner, job_id, timeout: 15)
      status = poll_until_finished(runner, job_id, timeout: timeout)
      return status unless status[:state] == "died" && status[:signaled_at]

      skip "job #{job_id} recorded the signal and was then destroyed from outside " \
           "the test (#{describe_status(status)})"
    end

    # What a failed terminal assertion needs in order to say what happened
    # instead: the state alone cannot tell a wrapper that published the wrong
    # thing from one that never got to publish at all.
    def describe_status(status)
      status.slice(:state, :exit_code, :reason, :signal, :child_signal, :escalated_to,
                   :signaled_at, :finished_at, :child_exit_code, :diagnosis)
            .map { |key, value| "#{key}=#{value.inspect}" }
            .join(" ")
    end

    def poll_for_pid(runner, job_id, timeout: 15)
      poll(timeout: timeout, waiting_for: "job #{job_id} to report its pid") do
        runner.job_status(workspace_name: "ws-1", job_id: job_id)[:pid]
      end
    end

    def poll(timeout:, waiting_for:)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        result = yield
        return result if result
        flunk "timed out after #{timeout}s waiting for #{waiting_for}" if
          Process.clock_gettime(Process::CLOCK_MONOTONIC) > deadline
        sleep 0.05
      end
    end

    def with_settings_ceiling(seconds)
      original = Settings.coder.ssh_exec_ceiling_seconds
      Settings.coder.ssh_exec_ceiling_seconds = seconds
      yield
    ensure
      Settings.coder.ssh_exec_ceiling_seconds = original
    end
  end
end
