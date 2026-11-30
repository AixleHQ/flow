# frozen_string_literal: true

module Coder
  module Core
    # What an integration's pool is and what a machine prefix may be, for the entry
    # points that show or check them (the connect form, `coder:audit_pools`). The
    # rules live in `Coder::Infrastructure::Pool`; this is the way to them from
    # outside the namespace.
    module PoolRules
      MAX_PREFIX_LENGTH = Coder::Infrastructure::Pool::MAX_PREFIX_LENGTH

      module_function

      def valid_prefix?(prefix) = Coder::Infrastructure::Pool.valid_prefix?(prefix)

      def suggest_prefix(name) = Coder::Infrastructure::Pool.suggest_prefix(name)

      # Whether the workspace `name` belongs to the pool of `prefix`.
      def matches?(prefix, name) = Coder::Infrastructure::Pool.matches?(prefix, name)

      # The workspaces the integration's token owns, as Coder lists them (hashes with a
      # "name"), without the pool filter. Raises `Coder::Errors::OperationError`,
      # `AuthenticationError` or `ConfigurationError` when they cannot be listed.
      def own_workspaces(integration)
        Coder::Infrastructure::WorkspaceService.new(integration).list(own: true)
      end
    end
  end
end
