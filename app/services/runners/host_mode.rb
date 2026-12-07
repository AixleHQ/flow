# frozen_string_literal: true

module Runners
  # What the platform knows of the `host` execution mode on Coder
  # (docs/design/agent-runtimes/runner-host-mode.md): whether a runner's workspaces are
  # installed to host sessions themselves, and the runner version that does it.
  #
  # Row 20c delivers the machine only. `install?` is false for every runner until row 20f
  # declares the `execution_mode` key and reads it here, so no workspace is installed with
  # `--host-sessions` before then.
  module HostMode
    # The lowest runner version that hosts sessions (the host protocol of §3.7). The
    # runner's pin (`runners.release.recommended_version`) is not raised before row 20e,
    # so a host runner is refused a launch until it is.
    MIN_RUNNER_VERSION = "0.7.0"

    module_function

    # Whether the runner's workspaces are installed with `--host-sessions`.
    def install?(_runner) = false

    # Whether a runner of `version` (a version string, or an Infrastructure::Gateway::Version)
    # hosts sessions. A missing or malformed version does not.
    def supported_by?(version)
      parsed = Infrastructure::Gateway::Version.parse(version.to_s)
      !parsed.nil? && parsed >= Infrastructure::Gateway::Version.parse(MIN_RUNNER_VERSION)
    end
  end
end
