# frozen_string_literal: true

module Sessions
  # Destroys the sessions a deleted project left behind (Project#mark_sessions_for_purge),
  # with their logs and checkpoint archive in storage, their usage and the record of the
  # config items they read. A session whose runtime still holds its admission is left for
  # the next run, and so is one whose files storage failed to delete.
  class DetachedPurge
    def self.call = new.call

    def call
      result = { purged: 0, pending: 0 }
      TerminalSession.where.not(purge_requested_at: nil).find_each do |session|
        result[purge(session) ? :purged : :pending] += 1
      end
      result
    end

    private

    def purge(session)
      return false if releasing?(session)

      delete_files(session)
      TerminalSession.transaction do
        ConfigItemAccess.where(terminal_session_id: session.id).delete_all
        session.destroy || raise(ActiveRecord::Rollback)
      end.present?
    rescue StandardError => e
      Rails.logger.error("[DetachedPurge] session=#{session.id}: #{e.class}: #{e.message}")
      false
    end

    def releasing?(session)
      admission = session.session_admission
      admission.present? && admission.released_at.nil?
    end

    # Before the rows: Shrine deletes the files only after the rows are gone, so a storage
    # error there would leave files nothing points at any more. Shrine's second delete,
    # of files already gone, is harmless.
    def delete_files(session)
      session.session_logs.each { |log| log.file_attacher.destroy_attached }
      session.session_checkpoint&.archive_attacher&.destroy_attached
    end
  end
end
