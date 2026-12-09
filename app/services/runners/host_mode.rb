# frozen_string_literal: true

module Runners
  # What the platform knows of the `host` execution mode on Coder
  # (docs/design/agent-runtimes/runner-host-mode.md): whether a runner's workspaces are
  # installed to host sessions themselves.
  #
  # Row 20c delivers the machine only. `install?` is false for every runner until row 20f
  # declares the `execution_mode` key and reads it here, so no workspace is installed with
  # `--host-sessions` before then.
  module HostMode
    module_function

    # Whether the runner's workspaces are installed with `--host-sessions`.
    def install?(_runner) = false
  end
end
