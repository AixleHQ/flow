# frozen_string_literal: true

class Web::Company::Projects::SettingsController < Web::Company::Projects::ApplicationController
  def show
    render inertia: "Projects/Settings/SettingsPage", props: {
      project: settings_project_props,
      concurrency: concurrency_props,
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
      errors.merge!(apply_worker_limits) if params.key?(:worker_limits)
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

  def project_params
    params.require(:project).permit(:name, :description, :preferred_artifacts_language, :state)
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
  # the two were separate. The page still sends it outside SaaS, and a page
  # loaded before a deploy sends it everywhere.
  def apply_concurrency_limit
    refusal = limit_refusal
    return { concurrency: refusal } if refusal

    requested = params[:concurrency].to_s.strip.presence
    errors = save_limits(guaranteed: requested, max: requested)
    errors.empty? ? {} : { concurrency: errors.values.join(", ") }
  end

  def apply_worker_limits
    refusal = limit_refusal
    return { guaranteed: refusal } if refusal

    limits = params.require(:worker_limits)
    save_limits(guaranteed: limits[:guaranteed].to_s.strip.presence, max: limits[:max].to_s.strip.presence)
  end

  def limit_refusal
    return Web::Company::SettingsController::TRIAL_REFUSAL if Billing::Trial.workers_fixed?(current_company)

    "Only a company admin can change the session limit" unless settings_policy.manage_concurrency?
  end

  # Neither number means the project has no row: it is guaranteed nothing and
  # capped by the default.
  def save_limits(guaranteed:, max:)
    if guaranteed.nil? && max.nil?
      concurrency_limit_record&.destroy
      return {}
    end

    record = concurrency_limit_record ||
             SessionConcurrencyLimit.new(scope_type: "Project", scope_id: current_project.id)
    record.assign_attributes(guaranteed_sessions: guaranteed, max_sessions: max)
    # The mark asks for a review of the numbers; saving the name keeps it.
    if record.will_save_change_to_guaranteed_sessions? || record.will_save_change_to_max_sessions?
      record.set_before_split = false
    end
    return {} if record.save

    errors = {
      guaranteed: record.errors[:guaranteed_sessions].to_sentence.presence,
      max: record.errors[:max_sessions].to_sentence.presence
    }.compact
    errors.presence || { guaranteed: record.errors.full_messages.to_sentence }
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
      # Where we host, a project's guarantee and its cap are set apart.
      split: Deployment.saas?,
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
      can_delete: project.admin?(current_user) || current_project_membership&.admin? || false
    }
  end
end
