# frozen_string_literal: true

module Agents
  # How Sessions::Chat::Bridge starts a CLI for a session's chat interface
  # (BaseAdapter#chat_command).
  #
  #   dialect — the protocol the bridge speaks to it: "acp", "claude" or "codex"
  #   command — the CLI's command line, as the shell reads it
  #   env     — assignments the shell puts before the bridge, which the CLI inherits; a
  #             secret goes here, never into the command line the bridge could show
  #   model, effort — what the bridge asks the CLI for over the protocol, when the command
  #             line cannot carry it
  ChatCommand = Data.define(:dialect, :command, :env, :model, :effort) do
    def initialize(dialect:, command:, env: nil, model: nil, effort: nil) = super
  end
end
