# frozen_string_literal: true

module ContainerRuntime
  # A file #write_file! could not place in the container. `reason` is what the
  # container or the connection answered, nil when the runtime cannot say.
  class FileWriteError < StandardError
    attr_reader :reason

    def initialize(message, reason: nil)
      @reason = reason.presence
      super(message)
    end
  end
end
