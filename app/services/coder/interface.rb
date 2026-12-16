# frozen_string_literal: true

module Coder
  # The one module the rest of the application calls
  # (docs/design/agent-runtimes/runner-layers.md §11; test/services/coder/layering_test.rb).
  # Outside app/services/coder, code names `Coder::Interface`, `Coder::Holder` and
  # `Coder::Errors`, never the layers behind them: `Core` and `Infrastructure`.
  #
  # Every method is one call into `Core::*`, with the same arguments and the same answer.
  # The exceptions are the pool rules and the integration's own workspace list, which are
  # pure or read-only calls into `Infrastructure::*`. This module holds no logic and no
  # state, so a method here is the place to read what an entry point may ask of the Coder
  # services, and the place a layer can be moved without a caller noticing. A method a
  # caller needs and this module lacks is added here as a delegation.
  #
  #   Coder::Interface.allocate(integration: integration, holder: Coder::Holder.session(id))
  #   Coder::Interface.delete(integration: integration, holder: Coder::Holder.environment(id))
  module Interface
    module_function

    # -- A holder's workspace (Core::Allocator) ---------------------------------------

    # `wait: false` answers `Core::Allocator::Result`; the default answers the workspace's hash.
    def allocate(integration:, holder:, **options) = Core::Allocator.new(integration: integration, holder: holder).allocate(**options)
    def release(integration:, holder:, workspace_name:) = Core::Allocator.new(integration: integration, holder: holder).release(workspace_name: workspace_name)
    def delete(integration:, holder:) = Core::Allocator.new(integration: integration, holder: holder).delete
    def workspace_status(integration:, holder:, workspace_name:) = Core::Allocator.new(integration: integration, holder: holder).workspace_status(workspace_name)

    # The ids of the environment holders that hold a workspace through the integration.
    def environment_holder_ids(integration) = Infrastructure::LockService.new(integration).environment_holder_ids

    # Keeps the workspace's autostop deadline ahead (Infrastructure::WorkspaceService#extend_deadline):
    # answers :extended, :current, :manual, :not_running, :gone, :at_max_deadline or :refused, and
    # raises `Coder::Errors::OperationError` when Coder cannot be reached or refuses the call.
    def extend_deadline(integration:, workspace_name:, **options) = Infrastructure::WorkspaceService.new(integration).extend_deadline(workspace_name, **options)

    # -- What a holder does on a workspace it holds (Core::Commands) ------------------

    def exec!(...) = Core::Commands.exec!(...)
    def job_status(...) = Core::Commands.job_status(...)
    def prepare_repo!(...) = Core::Commands.prepare_repo!(...)

    # -- Schedules and the end of a session -------------------------------------------

    def reap_dead_workspaces = Core::DeadWorkspaceReaper.reap_all
    def sweep_expired_locks! = Core::Allocator.sweep_expired_locks!
    def release_all_for_session(session) = Core::Allocator.release_all_for_session(session)

    # -- The connect form (Core::IntegrationService) ----------------------------------

    def integration_service(...) = Core::IntegrationService.new(...)

    # -- The pool rules (Infrastructure::Pool, read-only) -----------------------------

    def valid_prefix?(prefix) = Infrastructure::Pool.valid_prefix?(prefix)
    def suggest_prefix(name) = Infrastructure::Pool.suggest_prefix(name)
    def max_prefix_length = Infrastructure::Pool::MAX_PREFIX_LENGTH
    # Whether the workspace `name` belongs to the pool of `prefix`.
    def prefix_matches?(prefix, name) = Infrastructure::Pool.matches?(prefix, name)
    # The workspaces the integration's token owns, as Coder lists them (hashes with a
    # "name"), without the pool filter. Raises `Coder::Errors::OperationError`,
    # `AuthenticationError` or `ConfigurationError` when they cannot be listed.
    def own_workspaces(integration) = Infrastructure::WorkspaceService.new(integration).list(own: true)
  end
end
