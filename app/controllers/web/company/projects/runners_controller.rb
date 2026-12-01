# frozen_string_literal: true

# A project's runners page: the project's own runners and the company's
# (Runner.visible_for_project). Only the project's own are managed here
# (docs/design/agent-runtimes/DESIGN.md §3.2).
#
# The policy authorizes the action (`dynamic_authorize!`), and the lookup
# decides which runner a request may touch: index and show find it among the
# visible runners, and every write among the project's own, so a company runner
# is not found by a write from this page.
class Web::Company::Projects::RunnersController < Web::Company::Projects::ApplicationController
  include RunnerRegistrationTokens
  include RunnerMachinesList

  requires_feature :external_runners

  def index
    render inertia: "Projects/Runners/RunnersPage", props: {
      runners: visible_runners.includes(:created_by, :environments, :integration).order(:name).map { |runner| RunnerResource.new(runner).to_h },
      runner_types: Runners::Interface.runner_types,
      integrations: coder_integrations,
      can_manage: runners_policy.create?
    }
  end

  def show
    runner = visible_runners.find(params[:id])

    render inertia: "Projects/Runners/RunnerPage", props: {
      runner: RunnerResource.new(runner).to_h,
      machines: machines_prop(runner),
      environments: environments_prop(runner),
      runner_types: Runners::Interface.runner_types,
      can_manage: runners_policy.update? && runner.project_id == current_project.id
    }
  end

  def create
    runner = current_project.runners.new(company: current_project.company, created_by: current_user)
    runner.assign_attributes(Runners::Interface.form_attributes(params, creating: true))

    if Runners::Interface.save_runner(runner)
      redirect_to company_project_runner_path(current_project, runner), notice: "Runner created"
    else
      redirect_to company_project_runners_path(current_project), inertia: { errors: runner.errors }
    end
  end

  def update
    runner = own_runners.find(params[:id])
    runner.assign_attributes(Runners::Interface.form_attributes(params, creating: false))

    if Runners::Interface.save_runner(runner)
      redirect_to company_project_runner_path(current_project, runner), notice: "Runner updated"
    else
      redirect_to company_project_runner_path(current_project, runner), inertia: { errors: runner.errors }
    end
  end

  # A soft delete that revokes in the same write (§2.5): workflows and past
  # sessions can still name the runner they used.
  def destroy
    Runners::Interface.delete_runner!(own_runners.find(params[:id]))
    redirect_to company_project_runners_path(current_project), notice: "Runner deleted"
  end

  # "Add machine": a single-use registration token for a `manual` runner of
  # the project, returned once (DESIGN.md §6.3). A company runner is not found.
  def registration_token
    render_registration_token(own_runners.find(params[:id]))
  end

  def disable = transition(:disable, "disabled")
  def enable = transition(:enable, "enabled")

  # §9.3: the runner is revoked, its credentials with it, and the sessions and machines it
  # had running end (Core::Registration.revoke_runner!).
  def revoke
    runner = own_runners.find(params[:id])
    return redirect_to(company_project_runner_path(current_project, runner), alert: "A #{runner.status} runner cannot be revoked") unless runner.may_revoke?

    Runners::Interface.revoke_runner!(runner)
    redirect_to company_project_runner_path(current_project, runner), notice: "Runner revoked"
  end

  private

  def transition(event, done)
    runner = own_runners.find(params[:id])

    unless runner.public_send(:"may_#{event}?")
      return redirect_to company_project_runner_path(current_project, runner),
                         alert: "A #{runner.status} runner cannot be #{done}"
    end

    runner.public_send(:"#{event}!")
    redirect_to company_project_runner_path(current_project, runner), notice: "Runner #{done}"
  end

  # What the page lists and shows: the project's own and the company's.
  def visible_runners
    Runner.visible_for_project(current_project)
  end

  # What the page manages: the project's own only.
  def own_runners
    current_project.runners.not_deleted
  end

  # The Coder integrations a project's own runner may be created on: the project's and the
  # company-wide ones (DESIGN.md §2.6).
  def coder_integrations
    Integration.coder_for_runner(company: current_company, project: current_project)
               .map { |integration| IntegrationPickerResource.new(integration).to_h }
  end

  def runners_policy
    Web::Company::Projects::RunnersPolicy.new(policy_context, :runners)
  end
end
