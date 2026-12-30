# frozen_string_literal: true

module Sessions
  # Whether the owners of live interactive sessions have the terminal open, and when each was
  # last active in it, for someone deciding whether to suspend one. tmux counts opening the
  # terminal, or its reconnecting, as activity. Work in the IDE does not show here.
  class TerminalPresence
    # One exec per session, on a page load: a container that does not answer must not hold up
    # the rest for long.
    BUDGET = 5.seconds

    # @return [Hash] session id => { open:, active_at: }, without the sessions that could not be read
    def self.read(sessions)
      deadline = clock + BUDGET
      sessions.reject(&:chat_interface?).each_with_object({}) do |session, found|
        break found if clock > deadline

        presence = of(session)
        found[session.id] = presence if presence
      end
    end

    def self.of(session)
      runtime = ContainerRuntime.for_session(session, op_timeout: BUDGET.to_i)
      clients = Snapshot.read(session, parts: %i[clients], runtime: runtime).clients
      return nil if clients.nil?

      active = clients.rows.filter_map { |read_only, active_at| active_at unless read_only }.max
      { open: active.present?, active_at: active && (clients.clock - active).seconds.ago }
    rescue StandardError => e
      Rails.logger.info("[Sessions::TerminalPresence] session=#{session.id} not read: #{e.class}: #{e.message}")
      nil
    end

    def self.clock = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    private_class_method :clock
  end
end
