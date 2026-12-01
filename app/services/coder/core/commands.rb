# frozen_string_literal: true

module Coder
  module Core
    # Commands — what a holder does on a workspace it holds: run a command over
    # SSH, read a detached job, prepare a repository. Each call repeats the same
    # three steps, which live here once: the hold check, the renewal of the hold
    # (`touch`), and the call to the infrastructure.
    #
    # The hold check is by holder, so it is the same for a session (the agents'
    # `coder_*` tools) and for an environment (a runner). A workspace the holder
    # does not hold raises `Coder::Errors::OperationError`; the SSH and repository
    # errors of the infrastructure (`Coder::Errors::CommandError`,
    # `Coder::Errors::RepoBootstrapError`) propagate for the caller to map.
    #
    # Every method does IO and is called outside a database transaction.
    module Commands
      class << self
        # Runs `command` on the workspace and returns the runner's result hash
        # (`exit_code`, `stdout`, `stderr`, `truncated`, ...). With `detach: true`
        # it starts the command detached and returns the job handle. `stdin_data` is
        # written to the command's standard input (a script a runner pipes to `sh`); a
        # detached command takes its input from the job's own channel, so the two do not
        # combine.
        def exec!(integration:, holder:, workspace_name:, command:, timeout: nil, detach: false, stdin_data: nil)
          raise ArgumentError, "a detached command takes no stdin_data" if detach && stdin_data
          hold!(integration, holder, workspace_name)

          runner = Coder::Infrastructure::SshRunner.new(integration)
          return runner.exec_detached(workspace_name: workspace_name, command: command) if detach

          options = { workspace_name: workspace_name, command: command, timeout: timeout }
          options[:stdin_data] = stdin_data if stdin_data
          runner.exec(**options)
        end

        # The state of a detached job started by `exec!`.
        def job_status(integration:, holder:, workspace_name:, job_id:, tail_lines: nil)
          hold!(integration, holder, workspace_name)

          Coder::Infrastructure::SshRunner.new(integration).job_status(
            workspace_name: workspace_name,
            job_id:         job_id,
            tail_lines:     tail_lines
          )
        end

        # Starts the clone (or the repair of one) of the repository the block
        # returns, and returns the job handle. The block is called once the hold is
        # checked, so a caller that has no hold is refused before anything else; a
        # block that returns nil starts nothing and the answer is nil. `session` is
        # the terminal session whose credentials the clone uses.
        def prepare_repo!(integration:, holder:, workspace_name:, session:, path: nil, ref: nil)
          hold!(integration, holder, workspace_name)

          repository = yield
          return if repository.nil?

          Coder::Infrastructure::RepoBootstrap.new(integration).prepare(
            workspace_name: workspace_name,
            repository:     repository,
            session:        session,
            path:           path,
            ref:            ref
          )
        end

        private

        # Renew on use: the lock's TTL then measures silence rather than time
        # since allocation, so a session that dies hard frees the workspace after
        # one idle window instead of holding it for the whole TTL, and a long
        # gate never loses its box mid-run.
        def hold!(integration, holder, workspace_name)
          locks = Coder::Infrastructure::LockService.new(integration)
          unless locks.held_by?(workspace_name: workspace_name, holder: holder)
            raise Coder::Errors::OperationError, "#{holder.kind} does not hold the lock for workspace #{workspace_name}"
          end

          locks.touch(workspace_name: workspace_name, holder: holder)
        end
      end
    end
  end
end
