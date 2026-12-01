# frozen_string_literal: true

module Coder
  # The errors a consumer of the Coder services may have to handle. They are
  # defined at the top of the namespace so that infrastructure raises them and
  # core raises and rescues them, without either layer owning them (as
  # `Runners::Errors` is for `Runners`).
  module Errors
    # Coder refused or failed an operation on a workspace.
    class OperationError < StandardError; end

    # Coder refused a request because the account is out of quota. A kind of
    # `OperationError`, so a caller that does not care keeps rescuing that.
    class QuotaError < OperationError; end

    # The pool has no workspace to give to the holder.
    class ExhaustedError < StandardError; end

    # The integration has no URL or session token to talk to Coder with.
    class ConfigurationError < StandardError; end

    # Coder could not verify the integration's session token: it refused it, or it
    # did not answer. `rejected?` tells the two apart.
    class AuthenticationError < StandardError
      attr_reader :status

      def initialize(message = nil, status: nil)
        super(message)
        @status = status
      end

      def rejected?
        [ 401, 403 ].include?(status)
      end
    end

    # The workspace is held by another holder, or not by this one.
    class LockNotAcquired < StandardError; end

    # The connect form or the settings form refused an input: a setting on an
    # integration that is not a Coder one, or a lock TTL that is not a number.
    # Not the token error above: the integrations controller maps it to a message.
    class IntegrationConfigurationError < StandardError; end

    # The connect form could not accept the connection. `code` is "validation_failed",
    # "not_authorized" (Coder refused the token) or "unreachable" (Coder could not be
    # asked).
    class IntegrationConnectionError < StandardError
      attr_reader :code

      def initialize(message, code:)
        super(message)
        @code = code
      end
    end

    # A command or a job could not be started or read on the workspace over SSH.
    class CommandError < StandardError; end

    # A repository could not be prepared on the workspace.
    class RepoBootstrapError < StandardError; end

    # Exit code a repository-preparation job uses when the requested `ref` is
    # neither a branch, a tag nor a commit on origin. Distinct from 1 so an agent
    # can tell "you asked for a revision that does not exist" apart from a clone
    # that broke.
    REF_NOT_FOUND_EXIT_CODE = 3
  end
end
