# frozen_string_literal: true

module Notifications
  class FanOutJob < ApplicationJob
    queue_as :default

    discard_on ActiveJob::DeserializationError

    def perform(payload)
      FanOut.call(payload)
    end
  end
end
