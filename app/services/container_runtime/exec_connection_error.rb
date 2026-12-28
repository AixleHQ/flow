# frozen_string_literal: true

module ContainerRuntime
  # The connection carrying an exec could not be made, or broke before the command's
  # exit status came. Raised only to a caller that passes `raise_on_connection_error`,
  # or `require_status` for a stream closed without one or a failure Status without an
  # exit code. The command may still be running in the container.
  class ExecConnectionError < StandardError; end
end
