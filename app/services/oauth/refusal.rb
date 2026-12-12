# frozen_string_literal: true

module Oauth
  # A connect the flow turns down for a reason the person can act on (a permission their
  # company does not allow, an account that is not theirs). Its message is shown to them,
  # so it never carries token material. Nothing is stored.
  class Refusal < TokenExchangeError; end
end
