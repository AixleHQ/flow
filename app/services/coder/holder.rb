# frozen_string_literal: true

module Coder
  # Who holds a workspace: a terminal session (`Holder.session(id)`) or a
  # runner's environment (`Holder.environment(id)`). It is the one value both
  # consumers of the Coder services pass in, so it sits at the top of the
  # namespace, not in a layer.
  #
  # `kind` decides the key of the holder's id in the lock value and whether the
  # hold expires, so a caller cannot ask for the wrong one.
  HOLDER_VALUE_KEYS = { session: "terminal_session_id", environment: "runner_environment_id" }.freeze

  Holder = Data.define(:kind, :id) do
    def self.session(id)     = new(kind: :session, id: id)
    def self.environment(id) = new(kind: :environment, id: id)

    def initialize(kind:, id:)
      kind = kind.to_sym
      raise ArgumentError, "unknown holder kind #{kind.inspect}" unless HOLDER_VALUE_KEYS.key?(kind)
      raise ArgumentError, "a holder needs an id" if id.to_s.empty?

      super(kind: kind, id: id.to_s)
    end

    def session?     = kind == :session
    def environment? = kind == :environment

    # An environment holder's hold has no expiry and no renewal.
    def explicit? = environment?

    # The key of the holder's id inside the lock value.
    def value_key = HOLDER_VALUE_KEYS.fetch(kind)
  end
end
