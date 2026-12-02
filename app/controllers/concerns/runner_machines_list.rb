# frozen_string_literal: true

# The Machines or Environments section of a runner's page, for the two runners
# controllers (docs/design/agent-runtimes/DESIGN.md §2.5, §11, runner-coder.md §12):
# read-only, the same on the company's and the project's page. The controller has
# already found the runner in its own scope. A runner whose environments the platform
# makes lists them as environments; a `manual` runner's page keeps its machines.
module RunnerMachinesList
  extend ActiveSupport::Concern

  private

  def machines_prop(runner)
    return [] if runner.provisioned?

    RunnerMachineResource.new(Runners::Interface.list_environments(runner)).to_h
  end

  def environments_prop(runner)
    return [] unless runner.provisioned?

    RunnerEnvironmentResource.new(Runners::Interface.list_environments(runner)).to_h
  end
end
