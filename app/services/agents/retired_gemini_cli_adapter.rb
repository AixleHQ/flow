# frozen_string_literal: true

module Agents
  # Flow no longer starts sessions on Gemini CLI (AgentRuntime.retired). One that was already
  # running can last another 23 hours, and its cleanup, logs, chat and checkpoint still go
  # through an adapter: without one the cleanup fails and leaves the container behind.
  class RetiredGeminiCliAdapter < BaseAdapter
    def home_dir = "/home/gemini"
    def context_file_path = "#{home_dir}/.gemini/GEMINI.md"
    def session_log_paths = super + %w[/var/log/mitm/http.log]
    def auth_file_paths = []
    def conversation_paths = %w[.gemini/tmp/workspace]
  end
end
