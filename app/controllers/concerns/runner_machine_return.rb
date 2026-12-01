# frozen_string_literal: true

# Revoke and Rebuild for an environment of a runner, for the two machines controllers
# (docs/design/agent-runtimes/DESIGN.md §9.3). The controller
# has already found the runner in its own scope and the policy has authorized
# the action; the machine is looked up among that runner's own.
module RunnerMachineReturn
  extend ActiveSupport::Concern

  private

  # Revoke of one machine or environment (§9.3): the machine is `gone` and its credentials are
  # revoked, and the session it held ends (`Core::Registration.end_registration!`, which
  # accepts a runner revoked meanwhile). A machine already `gone` has nothing
  # left to revoke.
  def revoke_machine(runner)
    machine = runner.environments.find(params[:id])
    name = machine.label
    if Runners::Interface.revoke!(machine)
      { notice: revoked_notice(machine, name) }
    else
      { alert: "#{name} is already gone." }
    end
  end

  # What a revoke leaves to do: nothing for an environment the platform made (its workspace is
  # deleted), the machine's cleanup for one an operator registered.
  def revoked_notice(machine, name)
    return "#{name} is revoked. Its workspace is deleted." if machine.runner.provisioned?

    "#{name} is revoked. Its credentials stopped working; remove what is left on the machine yourself."
  end

  # Rebuild of one environment of a runner whose environments the platform makes
  # (runner-coder.md §12): its workspace is deleted, and the next session gets a new
  # one. Not for an environment that holds a session, or for a `manual` machine.
  def rebuild_machine(runner)
    environment = runner.environments.find(params[:id])
    name = environment.label
    if Runners::Interface.rebuild!(environment)
      { notice: "#{name} is being rebuilt. Its workspace is deleted." }
    else
      { alert: "#{name} is already being deleted or gone." }
    end
  rescue Runners::Errors::UnsupportedOperation => e
    { alert: e.message }
  end
end
