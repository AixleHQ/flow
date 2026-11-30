# frozen_string_literal: true

require "test_helper"

module Sessions
  # The daily purge of the sessions a deleted project left behind.
  class DetachedPurgeTest < ActiveSupport::TestCase
    include CheckpointStorageHelper

    # A log store that refuses deletes while `failing`, as object storage does when it
    # is unreachable.
    class FlakyStore < Shrine::Storage::Memory
      attr_accessor :failing

      def delete(id)
        raise IOError, "storage unavailable" if failing

        super
      end
    end

    setup do
      @company = create(:company)
      @user = create(:user, :admin, company: @company)
      @project = create(:project, company: @company, owner: @user)
    end

    teardown do
      restore_checkpoint_storage
      SessionLogUploader.storages[:store] = @log_store_original if @log_store_original
    end

    def marked_session(**attrs)
      create(:terminal_session, :agent_session, :collected, user: @user, company: @company, **attrs)
        .tap { |session| session.update_columns(purge_requested_at: 1.hour.ago) }
    end

    test "destroys a marked session with its log files, checkpoint archive, usage and config-item reads" do
      use_checkpoint_storage
      session = marked_session
      log = create(:session_log, :with_file, terminal_session: session)
      log_file = log.file
      archive = create_checkpoint(session).archive
      UsageStatistic.create!(terminal_session: session, cost_cents: 120)
      ConfigItemAccess.record!(config_item: create(:config_item, scope: @project), session: session, user: @user)

      result = DetachedPurge.call

      assert_equal({ purged: 1, pending: 0 }, result)
      assert_not TerminalSession.exists?(session.id)
      assert_not SessionLog.exists?(log.id)
      assert_not log_file.exists?, "the log file is still in storage"
      assert_not archive.exists?, "the checkpoint archive is still in storage"
      assert_not UsageStatistic.exists?(terminal_session_id: session.id)
      assert_not ConfigItemAccess.exists?(terminal_session_id: session.id)
    end

    test "keeps a session whose files storage failed to delete, and purges it once storage answers" do
      @log_store_original = SessionLogUploader.storages[:store]
      store = SessionLogUploader.storages[:store] = FlakyStore.new
      session = marked_session
      log_file = create(:session_log, :with_file, terminal_session: session).file
      store.failing = true

      assert_equal({ purged: 0, pending: 1 }, DetachedPurge.call)
      assert TerminalSession.exists?(session.id)
      assert log_file.exists?

      store.failing = false

      assert_equal({ purged: 1, pending: 0 }, DetachedPurge.call)
      assert_not TerminalSession.exists?(session.id)
      assert_not log_file.exists?
    end

    test "leaves sessions that are not marked, with or without a project" do
      in_project = create(:terminal_session, :agent_session, :collected, user: @user, project: @project)
      without_project = create(:terminal_session, :agent_session, :collected, user: @user, company: @company)
      login = create(:terminal_session, :auth_setup, user: @user, company: @company)

      assert_equal({ purged: 0, pending: 0 }, DetachedPurge.call)
      assert [ in_project, without_project, login ].all? { |session| TerminalSession.exists?(session.id) }
    end

    test "waits for a marked session whose runtime has not released its admission, and purges it once it has" do
      with_company_limit(@company, 1)
      session = create(:terminal_session, :agent_session, user: @user, project: @project)
      admission = SessionAdmissionService.enqueue!(session)
      session.update_columns(project_id: nil, purge_requested_at: 1.hour.ago)

      assert_equal({ purged: 0, pending: 1 }, DetachedPurge.call)
      assert TerminalSession.exists?(session.id)

      SessionAdmissionService.release!(admission)

      assert_equal({ purged: 1, pending: 0 }, DetachedPurge.call)
      assert_not TerminalSession.exists?(session.id)
    end
  end
end
