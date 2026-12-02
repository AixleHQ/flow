# frozen_string_literal: true

require "test_helper"

module SessionToolStats
  class RecorderTest < ActiveSupport::TestCase
    setup do
      @user = create(:user)
      @session = create(:terminal_session, user: @user)
      @tool_name = "tool_#{SecureRandom.hex(4)}"
    end

    def stat
      SessionToolStat.find_by(terminal_session: @session, tool_name: @tool_name)
    end

    test "the first call creates the row" do
      assert_equal :ok, Recorder.record(terminal_session: @session, tool_name: @tool_name, outcome: :succeeded, duration_ms: 40)

      assert_equal [ 1, 0, 40, "platform" ], [ stat.calls, stat.failures, stat.duration_ms, stat.source ]
      assert_nil stat.step_run_id
      assert_equal stat.first_called_at, stat.last_called_at
    end

    test "further calls add up and leave step_run_id and first_called_at alone" do
      step_run = create(:step_run, terminal_session: @session)
      Recorder.record(terminal_session: @session, tool_name: @tool_name, outcome: :succeeded, duration_ms: 10)
      first_called_at = stat.first_called_at

      travel 1.minute do
        Recorder.record(terminal_session: @session, tool_name: @tool_name, outcome: :failed, duration_ms: 5)
      end

      assert_equal [ 2, 1, 15 ], [ stat.calls, stat.failures, stat.duration_ms ]
      assert_equal first_called_at, stat.first_called_at
      assert_operator stat.last_called_at, :>, first_called_at
      assert_equal step_run.id, stat.step_run_id
    end

    test "stamps the step run of the session on insert" do
      step_run = create(:step_run, terminal_session: @session)

      Recorder.record(terminal_session: @session, tool_name: @tool_name, outcome: :succeeded, duration_ms: 1)

      assert_equal step_run.id, stat.step_run_id
    end

    test "rejects an unknown outcome" do
      assert_raises(ArgumentError) do
        Recorder.record(terminal_session: @session, tool_name: @tool_name, outcome: :refused, duration_ms: 1)
      end
    end

    test "track returns the block's value and counts a zero exit code as succeeded" do
      result = Recorder.track(terminal_session: @session, tool_name: @tool_name) { { exit_code: 0, stdout: "ok" } }

      assert_equal({ exit_code: 0, stdout: "ok" }, result)
      assert_equal [ 1, 0 ], [ stat.calls, stat.failures ]
    end

    test "track counts a non-zero exit code as failed" do
      Recorder.track(terminal_session: @session, tool_name: @tool_name) { { exit_code: 1 } }

      assert_equal [ 1, 1 ], [ stat.calls, stat.failures ]
    end

    test "track counts a raised exception as failed and re-raises it" do
      assert_raises(RuntimeError) do
        Recorder.track(terminal_session: @session, tool_name: @tool_name) { raise "boom" }
      end

      assert_equal [ 1, 1 ], [ stat.calls, stat.failures ]
    end

    test "a write that raises is logged and never changes the result" do
      SessionToolStat.connection.stubs(:exec_update).raises(ActiveRecord::StatementInvalid, "down")
      Rails.logger.expects(:warn).with(regexp_matches(/\[SessionToolStats\] ActiveRecord::StatementInvalid/))

      result = Recorder.track(terminal_session: @session, tool_name: @tool_name) { { exit_code: 0 } }

      assert_equal({ exit_code: 0 }, result)
    end

    test "concurrent calls all count" do
      Recorder.record(terminal_session: @session, tool_name: @tool_name, outcome: :succeeded, duration_ms: 1)

      threads = Array.new(8) do
        Thread.new do
          ActiveRecord::Base.connection_pool.with_connection do
            Recorder.record(terminal_session: @session, tool_name: @tool_name, outcome: :succeeded, duration_ms: 1)
          end
        end
      end
      threads.each(&:join)

      assert_equal 9, stat.calls
    end
  end
end
