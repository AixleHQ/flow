# frozen_string_literal: true

require "test_helper"

module Sessions
  class PaneInputTest < ActiveSupport::TestCase
    setup do
      @runtime = stub_container_runtime
      user = create(:user, :with_company)
      project = create(:project, owner: user, company: user.companies.first)
      @session = create(:terminal_session, user: user, project: project, container_id: "ctr-pane")
      Rails.logger.stubs(:warn)
    end

    teardown do
      cleanup_runtime_overrides
    end

    # Two execs could fail between the text and its Enter, leaving an unsent draft in the
    # prompt box.
    test "types the text and submits it in one tmux call" do
      assert PaneInput.type(@session, "Continue; then finish.", runtime: @runtime)

      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "-l", "--", "Continue; then finish.", ";",
                       "run-shell", "sleep 0.2", ";", "send-keys", "-t", "agent", "Enter" ] ], @runtime.execs
    end

    # Typed, each newline would be an Enter that sends the lines before it on their own.
    test "pastes text with a line break or a tab, then submits it" do
      assert PaneInput.type(@session, "First\n\tsecond", runtime: @runtime)

      assert_equal [ [ "tmux", "set-buffer", "-b", "aixle-input", "--", "First\n\tsecond", ";",
                       "paste-buffer", "-p", "-d", "-b", "aixle-input", "-t", "agent", ";",
                       "run-shell", "sleep 1", ";", "send-keys", "-t", "agent", "Enter" ] ], @runtime.execs
    end

    # tmux ends a command at an argument that ends in ";" and drops the ";".
    test "escapes a semicolon that ends the text, so tmux keeps it" do
      PaneInput.type(@session, "Run it;", runtime: @runtime)

      assert_equal "Run it\\;", @runtime.execs.first[6]
    end

    test "types a message that starts with a dash as text, not as a flag" do
      PaneInput.type(@session, "-n is the dry run", runtime: @runtime)

      assert_equal [ "-l", "--", "-n is the dry run" ], @runtime.execs.first[4, 3]
    end

    test "presses keys by their tmux names" do
      assert PaneInput.press(@session, [ "C-c" ], runtime: @runtime)

      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "C-c" ] ], @runtime.execs
    end

    # Sent together, two Escapes arrive as one Alt+Escape.
    test "presses several keys one at a time" do
      PaneInput.press(@session, [ "Escape", "Escape" ], runtime: @runtime)

      assert_equal [ [ "tmux", "send-keys", "-t", "agent", "Escape", ";", "run-shell", "sleep 0.3", ";",
                       "send-keys", "-t", "agent", "Escape" ] ], @runtime.execs
    end

    test "answers false when tmux refuses the keys" do
      @runtime.fail_exec("send-keys")

      refute PaneInput.type(@session, "hello", runtime: @runtime)
    end

    test "answers false when the exec itself fails" do
      @runtime.raise_on_exec("send-keys")

      refute PaneInput.type(@session, "hello", runtime: @runtime)
    end

    test "types nothing into a session without a container" do
      @session.update_columns(container_id: nil)

      refute PaneInput.type(@session, "hello", runtime: @runtime)
      assert_empty @runtime.execs
    end
  end
end
