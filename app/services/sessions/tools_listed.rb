# frozen_string_literal: true

module Sessions
  # When the session's agent first listed its Flow tools (Tools::MCPRequestHandler). A CLI
  # whose turn starts only with the tools it has already listed is given its prompt after
  # that (Agents::BaseAdapter#prompt_waits_for_tools?).
  module ToolsListed
    KEY = "tools_listed_at"
    INTERVAL = 0.5

    def self.record!(session)
      return if session.metadata.to_h.key?(KEY)

      session.merge_jsonb!(:metadata, KEY => Time.current.iso8601(3))
    end

    def self.forget!(session)
      session.remove_jsonb_keys!(:metadata, KEY)
    end

    def self.listed?(session)
      TerminalSession.where(id: session.id).where("metadata ? :key", key: KEY).exists?
    end

    # @return [Boolean] whether the tools were listed within `timeout` seconds
    def self.wait(session, timeout:)
      deadline = Process.clock_gettime(Process::CLOCK_MONOTONIC) + timeout
      loop do
        return true if listed?(session)
        return false if Process.clock_gettime(Process::CLOCK_MONOTONIC) >= deadline

        sleep INTERVAL
      end
    end
  end
end
