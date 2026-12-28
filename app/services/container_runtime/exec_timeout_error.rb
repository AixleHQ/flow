# frozen_string_literal: true

module ContainerRuntime
  # Raised only to a caller that passes `raise_on_timeout`. The command may still
  # be running in the container.
  class ExecTimeoutError < StandardError; end
end
