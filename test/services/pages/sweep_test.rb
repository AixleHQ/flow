# frozen_string_literal: true

require "test_helper"

module Pages
  class SweepTest < ActiveSupport::TestCase
    setup do
      @project = create(:project, :standalone)
      TemporalService.stubs(:send_signal).returns({ ok: true })
    end

    def agent_session(state: :ready, **attrs)
      create(:terminal_session, :agent_session, user: @project.owner, project: @project, mode: "interactive",
                                                state: state, container_id: "container-#{SecureRandom.hex(4)}", **attrs)
    end

    test "the agent of a page that stopped being live is stopped; a live page's is left alone" do
      dead_session = agent_session(state: :running)
      off = create(:page, :off, project: @project, chat_enabled: true, current_session: dead_session)
      live = create(:page, project: @project, chat_enabled: true, current_session: agent_session(state: :running))

      result = Sweep.call

      assert_equal 1, result[:stopped]
      assert_nil off.reload.current_session
      assert_equal "finished", dead_session.reload.state
      assert_equal "running", live.reload.current_session.state
    end

    test "an agent ready for longer than its page's suspend-after is suspended; a younger one is not" do
      freeze_time do
        due = agent_session(ready_at: 20.minutes.ago, temporal_workflow_id: "agent-session-due")
        young = agent_session(ready_at: 5.minutes.ago, temporal_workflow_id: "agent-session-young")
        create(:page, project: @project, chat_enabled: true, suspend_after_minutes: 15, current_session: due)
        create(:page, project: @project, chat_enabled: true, suspend_after_minutes: 15, current_session: young)

        assert_equal 1, Sweep.call[:suspended]

        assert_equal "finishing", due.reload.state
        assert due.metadata.key?(Sessions::Suspension::REQUESTED_KEY)
        assert_equal "ready", young.reload.state
      end
    end

    test "a page turned off more than thirty days ago is deleted with its files; a recent one is kept" do
      store = ::Shrine.storages[:store]
      old = create(:page, :off, project: @project)
      store.upload(StringIO.new("<h1>old</h1>"), "#{old.storage_prefix}/v/1/index.html")
      old.update_column(:updated_at, 31.days.ago)
      recent = create(:page, :off, project: @project)

      assert_equal 1, Sweep.call[:deleted_pages]

      assert_not Page.exists?(old.id)
      assert_not store.exists?("#{old.storage_prefix}/v/1/index.html")
      assert Page.exists?(recent.id)
    end

    test "messages of an earlier conversation are deleted after thirty days; the current conversation is kept" do
      page = create(:page, project: @project, conversation_number: 2)
      archived = create(:page_message, page: page, conversation: 1, created_at: 31.days.ago)
      fresh_archived = create(:page_message, page: page, conversation: 1, created_at: 2.days.ago)
      current = create(:page_message, page: page, conversation: 2, created_at: 40.days.ago)

      assert_equal 1, Sweep.call[:deleted_messages]

      assert_equal [ fresh_archived.id, current.id ].sort, page.messages.pluck(:id).sort
      assert_not PageMessage.exists?(archived.id)
    end
  end
end
