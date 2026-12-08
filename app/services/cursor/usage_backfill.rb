# frozen_string_literal: true

module Cursor
  # Cursor::UsageBackfill — prices, a batch at a time, the ended Cursor sessions that have no
  # usage, from what Cursor billed. Sessions collected before the cleanup recorded their chats
  # are matched by their account and their time (Cursor::SessionUsage); an event another
  # session of the same account already holds is never taken twice. A session Cursor billed
  # nothing for keeps no usage, so batches walk by id, not by what is still unpriced. Each
  # session costs Cursor two or three requests, so the batch pauses between sessions.
  class UsageBackfill
    Counts = Struct.new(:sessions, :priced, :empty, :no_credential, :failed, :last_id, keyword_init: true)

    def initialize(since:, after_id: 0, limit: 25, pause: 0.5)
      @since = since
      @after_id = after_id
      @limit = limit
      @pause = pause
      @adapter = AgentCredentialsService.for("cursor_cli").adapter
    end

    def batch
      TerminalSession.ended.where(agent_type: "cursor_cli").where(created_at: @since..)
                     .where.not(started_at: nil).where.missing(:usage_statistic)
                     .where(id: (@after_id + 1)..).order(:id).limit(@limit)
    end

    # @return [Counts]
    def call
      counts = Counts.new(sessions: 0, priced: 0, empty: 0, no_credential: 0, failed: 0, last_id: @after_id)
      held = Hash.new { |hash, user_id| hash[user_id] = held_event_ids(user_id) }

      batch.each do |session|
        counts.sessions += 1
        counts.last_id = session.id
        next counts.no_credential += 1 unless credential?(session)

        @adapter.collect_usage(session, {}, retry_if_missing: false, exclude_event_ids: held[session.user_id])
        stat = session.reload.usage_statistic
        if stat
          counts.priced += 1
          held[session.user_id].merge(stat.events_data.map { |event| SessionUsage.event_key(event) })
        else
          counts.empty += 1
        end
        sleep(@pause) if @pause.positive?
      rescue StandardError => e
        counts.failed += 1
        Rails.logger.warn("[Cursor::UsageBackfill] session #{session.id}: #{e.class}: #{e.message}")
      end
      counts
    end

    private

    def credential?(session)
      SessionCompany.agent_credentials_for(session).exists?(agent_type: "cursor_cli")
    end

    def held_event_ids(user_id)
      UsageStatistic.joins(:terminal_session)
                    .where(source: Agents::CursorCliAdapter::USAGE_SOURCE,
                           terminal_sessions: { agent_type: "cursor_cli", user_id: user_id })
                    .where(terminal_sessions: { created_at: (@since - 1.day).. })
                    .pluck(:events_data).flatten.map { |event| SessionUsage.event_key(event) }.to_set
    end
  end
end
