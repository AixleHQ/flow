# frozen_string_literal: true

module GoogleAccess
  # Google refused the request itself: an API the exchange needs is not enabled in the
  # project, or the role names a scope or lifetime Google does not accept.
  class ConfigurationError < Error; end
end
