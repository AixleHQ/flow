# frozen_string_literal: true

class Web::Company::Projects::SettingsController < Web::Company::Projects::ApplicationController
  def show
    render inertia: "Projects/Settings/SettingsPage", props: {
      project: settings_project_props,
      concurrency: concurrency_props,
      task_budget_defaults: -> { current_project.task_budget_defaults.map { |row| TaskBudgetDefaultResource.new(row).to_h } },
      board_fields: -> { current_project.board_fields.map { |field| BoardFieldResource.new(field).to_h } },
      ownership: ownership_props
    }
  end

  # One save, all or nothing. A limit that does not fit the company budget
  # must not leave the name change committed behind it: the person is told the
  # settings were not saved, and that has to be true of all of them.
  def update
    errors = {}

    ActiveRecord::Base.transaction do
      errors[:visibility] = [ visibility_refusal ] if visibility_refusal
      errors.merge!(current_project.errors.to_hash) unless current_project.update(project_params)
      errors.merge!(apply_concurrency_limit) if params.key?(:concurrency)
      errors.merge!(apply_task_budgets) if params.key?(:task_budget_default)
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
    permitted << :visibility if settings_policy.change_visibility?
    params.fetch(:project, {}).permit(*permitted)
  end

  def visibility_refusal
    requested = params.dig(:project, :visibility)
    return if requested.nil? || requested.to_s == current_project.visibility.to_s || settings_policy.change_visibility?

    "Only the project's owner can change who sees it"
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

  # The project's default total budget of a task (docs/design/task-budgets.md §5): the
  # whole-task default row's `<measure>_budget` fields.
  def apply_task_budgets
    limits = params.expect(task_budget_default: TaskBudgets::Limits::BUDGET_FIELDS).to_h.symbolize_keys
    TaskBudgets::Defaults.replace!(project: current_project, workflow: nil, limits: limits)
    {}
  rescue TaskBudgets::Invalid => e
    { task_budgets: e.message }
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
      # A self-hosted installation sells no workers, so it shows no numbers.
      billed: Deployment.bills_capacity?,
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
      allocations: budget.breakdown(viewer: current_user),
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
      interactive_pages_available: Pages::Urls.enabled?,
      visibility: project.visibility,
      can_change_visibility: settings_policy.change_visibility?,
      has_members: project.project_collaborators.exists?
    }
  end
end
