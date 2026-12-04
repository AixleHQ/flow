# frozen_string_literal: true

module GoogleAccess
  # Every failure of a Google token exchange, translated from Google's answers so callers
  # and the UI never see raw HTTP (docs/design/google-integration.md §9).
  class Error < StandardError
    attr_reader :google_code

    def initialize(message = nil, google_code: nil)
      super(message)
      @google_code = google_code
    end
  end
end
