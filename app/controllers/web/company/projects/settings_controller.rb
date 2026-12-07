# frozen_string_literal: true

class Web::Company::Projects::SettingsController < Web::Company::Projects::ApplicationController
  def show
    render inertia: "Projects/Settings/SettingsPage", props: {
      project: settings_project_props,
      concurrency: concurrency_props,
      task_budgets: task_budgets_props,
      ownership: ownership_props
    }
  end

  # One save, all or nothing. A limit that does not fit the company budget
  # must not leave the name change committed behind it: the person is told the
  # settings were not saved, and that has to be true of all of them.
  def update
    errors = {}

    ActiveRecord::Base.transaction do
      errors.merge!(current_project.errors.to_hash) unless current_project.update(project_params)
      errors.merge!(apply_concurrency_limit) if params.key?(:concurrency)
      errors.merge!(apply_task_budgets) if params.key?(:task_budgets)
      raise ActiveRecord::Rollback if errors.any?
    end

    if errors.any?
      redirect_back fallback_location: company_project_settings_path(current_project),
                    inertia: { errors: errors }
    else
      redirect_to company_project_settings_path(current_project), notice: "Project updated successfully"
    end
  end

  private

  # Where we host, anyone who may change the project's settings sets the order
  # its own sessions get its workers in.
  def project_params
    permitted = %i[name description preferred_artifacts_language state interactive_pages_enabled]
    permitted << :queue_order if Deployment.saas?
    params.require(:project).permit(*permitted)
  end

  def settings_policy
    @settings_policy ||= Web::Company::Projects::SettingsPolicy.new(policy_context, current_project)
  end

  def concurrency_limit_record
    @concurrency_limit_record ||= SessionConcurrencyLimit.find_by(scope_type: "Project", scope_id: current_project.id)
  end

  # Returns the errors to report, empty when there was nothing to refuse. The
  # single-word key survives prop camelization unchanged, which a
  # `session_concurrency_limit` would not.
  #
  # One number is both the project's guarantee and its cap, as it was before
  # the two were separate. The page sends it outside SaaS, and a page loaded
  # before a deploy sends it everywhere. Where we host, a company admin sets the
  # two apart on the company's Workers page.
  def apply_concurrency_limit
    refusal = limit_refusal
    return { concurrency: refusal } if refusal

    requested = params[:concurrency].to_s.strip.presence
    errors = ProjectWorkerSettings.new(current_project).save_limits(guaranteed: requested, max: requested)
    errors.empty? ? {} : { concurrency: errors.values.join(", ") }
  end

  # The project's default total budget of a task (docs/design/task-budgets.md §5).
  def apply_task_budgets
    limits = params.require(:task_budgets).permit(*TaskBudgets::MEASURES).to_h
    TaskBudgets::Defaults.replace!(project: current_project, workflow: nil, limits: limits)
    {}
  rescue TaskBudgets::Invalid => e
    { task_budgets: e.message }
  end

  def task_budgets_props
    row = TaskBudgets::Defaults.for_workflow(project: current_project, workflow: nil)
    TaskBudgets::MEASURES.index_with { |measure| row&.limit(measure) }
  end

  def limit_refusal
    return Web::Company::SettingsController::TRIAL_REFUSAL if Billing::Trial.workers_fixed?(current_company)

    "Only a company admin can change the session limit" unless settings_policy.manage_concurrency?
  end

  def concurrency_props
    budget = SessionConcurrencyAllocation.new(
      company_id: current_project.company_id, excluding: concurrency_limit_record&.id
    )
    headroom = budget.available

    {
      max_sessions: concurrency_limit_record&.max_sessions,
      guaranteed_sessions: concurrency_limit_record&.guaranteed_sessions,
      set_before_split: concurrency_limit_record&.set_before_split || false,
      # Where we host, a project's guarantee and its cap are set apart, with its
      # priority, on the company's Workers page.
      split: Deployment.saas?,
      worker_priority: current_project.worker_priority,
      queue_order: current_project.queue_order,
      can_set_queue_order: settings_policy.update?,
      overdue_minutes: SessionAdmissionPolicy.max_wait.in_minutes.to_i,
      default: SessionAdmissionPolicy.scope_default("Project"),
      # What a project with no cap of its own runs at most.
      default_cap: SessionAdmissionPolicy.default_project_cap(current_project.company_id),
      company_limit: budget.company_limit,
      # What this project could be raised to right now. Nil means no limit.
      available: headroom,
      allocations: budget.breakdown,
      reservations_paused: budget.paused?,
      reserved_by_all: budget.reserved_by_all,
      effective_limit: budget.effective_limit,
      trial_workers: (Billing::Trial::WORKERS if Billing::Trial.workers_fixed?(current_company)),
      can_manage: settings_policy.manage_concurrency?
    }
  end

  def settings_project_props
    project = current_project
    {
      id: project.id,
      name: project.name,
      description: project.description,
      slug: project.slug,
      state: project.state,
      preferred_artifacts_language: project.preferred_artifacts_language,
      created_at: project.created_at.iso8601,
      updated_at: project.updated_at.iso8601,
      owner_name: project.owner.name,
      owner_email: project.owner.email,
      can_delete: project.admin?(current_user) || current_project_membership&.admin? || false,
      interactive_pages_enabled: project.interactive_pages_enabled,
      interactive_pages_available: Pages::Urls.enabled? && project.company.interactive_pages_enabled?
    }
  end
end
