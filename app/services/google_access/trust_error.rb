# frozen_string_literal: true

module GoogleAccess
  # The service account has no binding that lets this caller act as it, or the binding is
  # still applying (about two minutes after it is made).
  class TrustError < Error; end
end
