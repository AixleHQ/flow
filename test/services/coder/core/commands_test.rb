# frozen_string_literal: true

require "test_helper"

module Coder
  class CommandsTest < ActiveSupport::TestCase
    class RecordingSshRunner
      attr_reader :calls

      def initialize
        @calls = []
      end

      def exec(**args)
        @calls << [ :exec, args ]
        { exit_code: 0, stdout: "ok", stderr: "", truncated: false }
      end

      def exec_detached(**args)
        @calls << [ :exec_detached, args ]
        { job_id: "j1", detached: true }
      end

      def job_status(**args)
        @calls << [ :job_status, args ]
        { job_id: args[:job_id], state: "running" }
      end
    end

    class RecordingBootstrap
      attr_reader :calls

      def initialize
        @calls = []
      end

      def prepare(**args)
        @calls << args
        { job_id: "j2", detached: true }
      end
    end

    setup do
      company      = create(:company)
      user         = create(:user, :admin, company: company)
      @integration = create(:integration, :coder, :active, company: company, connected_by: user)
      @locks       = Coder::Infrastructure::LockService.new(@integration)
      @holder      = Coder::Holder.session(4242)
      @runner      = RecordingSshRunner.new
    end

    def hold(workspace_name = "ws-1", holder: @holder)
      @locks.acquire(workspace_name: workspace_name, workspace_id: "u1", holder: holder)
    end

    def with_runner(&block) = Coder::Infrastructure::SshRunner.stub(:new, ->(_integration) { @runner }, &block)

    test "exec! runs the command for a holder that holds the workspace" do
      hold

      result = with_runner do
        Coder::Core::Commands.exec!(integration: @integration, holder: @holder, workspace_name: "ws-1", command: "true", timeout: 5)
      end

      assert_equal "ok", result[:stdout]
      assert_equal [ [ :exec, { workspace_name: "ws-1", command: "true", timeout: 5 } ] ], @runner.calls
    end

    test "exec! passes the standard input to the command, and refuses it for a detached one" do
      hold

      with_runner do
        Coder::Core::Commands.exec!(integration: @integration, holder: @holder, workspace_name: "ws-1", command: "sh -s", stdin_data: "echo hi")
        assert_raises(ArgumentError) do
          Coder::Core::Commands.exec!(integration: @integration, holder: @holder, workspace_name: "ws-1", command: "sh", detach: true, stdin_data: "x")
        end
      end

      assert_equal [ [ :exec, { workspace_name: "ws-1", command: "sh -s", timeout: nil, stdin_data: "echo hi" } ] ], @runner.calls
    end

    test "exec! with detach starts the command detached" do
      hold

      result = with_runner do
        Coder::Core::Commands.exec!(integration: @integration, holder: @holder, workspace_name: "ws-1", command: "make", detach: true)
      end

      assert_equal "j1", result[:job_id]
      assert_equal [ :exec_detached ], @runner.calls.map(&:first)
    end

    test "a holder that does not hold the workspace is refused before any SSH call" do
      hold(holder: Coder::Holder.session(1))

      error = assert_raises(Coder::Errors::OperationError) do
        with_runner { Coder::Core::Commands.exec!(integration: @integration, holder: @holder, workspace_name: "ws-1", command: "true") }
      end

      assert_equal "session does not hold the lock for workspace ws-1", error.message
      assert_empty @runner.calls
    end

    test "job_status and prepare_repo! refuse a workspace the holder does not hold" do
      assert_raises(Coder::Errors::OperationError) do
        with_runner { Coder::Core::Commands.job_status(integration: @integration, holder: @holder, workspace_name: "ws-1", job_id: "j1") }
      end
      assert_raises(Coder::Errors::OperationError) do
        Coder::Core::Commands.prepare_repo!(integration: @integration, holder: @holder, workspace_name: "ws-1",
                                            session: Object.new) { flunk "the repository is read after the hold check" }
      end
    end

    test "job_status reads the job of a workspace the holder holds" do
      hold

      status = with_runner do
        Coder::Core::Commands.job_status(integration: @integration, holder: @holder, workspace_name: "ws-1", job_id: "j1", tail_lines: 5)
      end

      assert_equal "running", status[:state]
      assert_equal [ [ :job_status, { workspace_name: "ws-1", job_id: "j1", tail_lines: 5 } ] ], @runner.calls
    end

    test "prepare_repo! hands the clone to RepoBootstrap" do
      hold
      bootstrap  = RecordingBootstrap.new
      repository = Object.new
      session    = Object.new

      started = Coder::Infrastructure::RepoBootstrap.stub(:new, ->(_integration) { bootstrap }) do
        Coder::Core::Commands.prepare_repo!(integration: @integration, holder: @holder, workspace_name: "ws-1",
                                            session: session, path: "/root/app", ref: "abc") { repository }
      end

      assert_equal "j2", started[:job_id]
      assert_equal [ { workspace_name: "ws-1", repository: repository, session: session, path: "/root/app", ref: "abc" } ], bootstrap.calls
    end

    test "prepare_repo! starts nothing when there is no repository" do
      hold
      bootstrap = RecordingBootstrap.new

      started = Coder::Infrastructure::RepoBootstrap.stub(:new, ->(_integration) { bootstrap }) do
        Coder::Core::Commands.prepare_repo!(integration: @integration, holder: @holder, workspace_name: "ws-1",
                                            session: Object.new) { nil }
      end

      assert_nil started
      assert_empty bootstrap.calls
    end

    test "every call renews a session's hold" do
      hold
      original = @integration.integration_data.find_by(key: "coder:workspace_lock:ws-1").expires_at

      travel 5.minutes do
        with_runner { Coder::Core::Commands.exec!(integration: @integration, holder: @holder, workspace_name: "ws-1", command: "true") }
      end

      assert_operator @integration.integration_data.find_by(key: "coder:workspace_lock:ws-1").expires_at, :>, original
    end

    test "an environment holder runs commands on its workspace and its hold keeps no expiry" do
      environment = Coder::Holder.environment(9)
      hold("ws-env", holder: environment)

      with_runner { Coder::Core::Commands.exec!(integration: @integration, holder: environment, workspace_name: "ws-env", command: "true") }

      assert_nil @integration.integration_data.find_by(key: "coder:workspace_lock:ws-env").expires_at
      assert_equal 1, @runner.calls.size
    end
  end
end
