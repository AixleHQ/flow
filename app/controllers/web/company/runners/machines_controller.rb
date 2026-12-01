# frozen_string_literal: true

# A machine of a company runner (docs/design/agent-runtimes/DESIGN.md §3.2).
# The policy authorizes the action; the runner is found among the company-level
# runners, and the machine among that runner's own.
class Web::Company::Runners::MachinesController < Web::Company::ApplicationController
  include RunnerMachineReturn

  requires_feature :external_runners

  # Revoke for a machine or environment of the runner (§9.3).
  def revoke
    runner = company_runners.find(params[:settings_runner_id])
    redirect_to company_settings_runner_path(runner), **revoke_machine(runner)
  end

  # Rebuild for an environment of a `coder` runner: its workspace is deleted.
  def rebuild
    runner = company_runners.find(params[:settings_runner_id])
    redirect_to company_settings_runner_path(runner), **rebuild_machine(runner)
  end

  private

  def company_runners
    current_company.runners.not_deleted.company_level
  end
end
