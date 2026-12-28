# frozen_string_literal: true

module ContainerRuntime
  # Raised by #write_file! with what the runtime knows of why the file did not land.
  class WriteFileError < StandardError
    attr_reader :path, :exit_code, :reason

    def initialize(path:, exit_code: nil, reason: nil)
      @path = path
      @exit_code = exit_code
      @reason = reason.to_s.scrub.strip.truncate(300).presence
      super(build_message)
    end

    def permission_denied? = reason.to_s.include?("Permission denied")

    private

    def build_message
      cause = reason || ("exit #{exit_code}" if exit_code)
      [ "could not write #{path} into the container", cause ].compact.join(": ")
    end
  end
end
