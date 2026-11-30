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
  end
end
