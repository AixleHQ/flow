# frozen_string_literal: true

class Web::Company::SettingsController < Web::Company::ApplicationController
  # A company with no limit is one nobody is invoiced for. Granting that is ours,
  # from the admin; it is not something a company does to itself.
  UNBOUNDED_REFUSAL = "The session limit cannot be left empty — ask us if this company should run without one"
  TRIAL_REFUSAL = "The free trial runs one worker — add a card to choose how many"

  def show
    render inertia: "Company/Settings/SettingsPage", props: props
  end

  # One save, all or nothing, for the same reason the project's settings are:
  # a capacity change that is refused must not leave a rename committed behind
  # it, or "settings were not saved" is a lie about half of them.
  def update
    errors = {}

    ActiveRecord::Base.transaction do
      current_company.logo = nil if clear_logo?
      errors.merge!(current_company.errors.to_hash) unless current_company.update(company_params)
      errors.merge!(apply_capacity) if params.key?(:capacity)
      raise ActiveRecord::Rollback if errors.any?
    end

    if errors.any?
      redirect_back fallback_location: company_settings_path, inertia: { errors: errors }
    else
      announce_workers_change
      # Back to the tab the edit came from: auto-join is saved from Access, the
      # rest from General, and landing on the other one reads as a lost change.
      redirect_back fallback_location: company_settings_path, notice: update_notice
    end
  end

  private

  def settings_policy
    @settings_policy ||= Web::Company::SettingsPolicy.new(policy_context, current_company)
  end

  def company_params
    return {} unless settings_policy.update?

    permitted = %i[display_name logo primary_color secondary_color]
    permitted << :auto_accept_users if settings_policy.manage_access?
    params.fetch(:company, {}).permit(*permitted)
  end

  # Shrine's remove_attachment plugin is not loaded, so clearing is explicit. A
  # logo that can be set and never unset is a trap: the wrong file is permanent.
  def clear_logo?
    settings_policy.update? && params.dig(:company, :remove_logo).to_s == "true"
  end

  def capacity_limit_record
    @capacity_limit_record ||= SessionConcurrencyLimit.find_by(scope_type: "Company", scope_id: current_company.id)
  end

  # The single-word key survives prop camelization unchanged, which a
  # `session_concurrency_limit` would not.
  def apply_capacity
    return { capacity: TRIAL_REFUSAL } if Billing::Trial.workers_fixed?(current_company)
    return { capacity: capacity_refusal } unless settings_policy.manage_capacity?

    requested = params[:capacity].to_s.strip
    before = capacity_limit_record&.max_sessions

    if requested.empty?
      return { capacity: UNBOUNDED_REFUSAL } if Deployment.bills_capacity?

      capacity_limit_record&.destroy
      audit_workers_change(before, nil)
      return {}
    end

    record = capacity_limit_record ||
             SessionConcurrencyLimit.new(scope_type: "Company", scope_id: current_company.id)
    record.max_sessions = requested
    unless record.save
      return { capacity: record.errors[:max_sessions].to_sentence.presence || record.errors.full_messages.to_sentence }
    end

    audit_workers_change(before, record.max_sessions)
    {}
  end

  def capacity_refusal
    return "Only an owner of #{current_company.name} can change the number of workers" unless current_membership&.owner?

    "Only this installation's administrator can change the session limit"
  end

  def update_notice
    return "Company settings updated" unless params.key?(:capacity)

    "Workers set to #{params[:capacity].to_s.strip.presence || 'no limit'}"
  end

  def audit_workers_change(from, to)
    return if from == to

    @workers_change = { from: from, to: to }
    Audit.create!(
      auditable: current_company, action: "workers_changed", audited_changes: { "max_sessions" => [ from, to ] },
      user: true_user, username: true_user.email, remote_address: request.remote_ip, request_uuid: request.uuid,
      comment: "#{true_user.email} changed workers from #{from || 'no limit'} to #{to || 'no limit'}"
    )
  end

  # After the commit: the transaction can still roll the change back.
  def announce_workers_change
    return unless @workers_change

    Feedback::WorkersChangeAnnouncement.later(current_company, **@workers_change, by: true_user, as: current_user)
  end

  def props
    {
      company: company_props,
      capacity: capacity_props,
      can_manage: settings_policy.update?
    }
  end

  def company_props
    {
      name: current_company.name,
      display_name: current_company.display_name,
      email_domain: current_company.email_domain,
      logo_url: current_company.logo_url,
      primary_color: current_company.primary_color,
      secondary_color: current_company.secondary_color,
      auto_accept_users: current_company.auto_accept_users
    }
  end

  def capacity_props
    allocation = SessionConcurrencyAllocation.new(company_id: current_company.id)

    {
      max_sessions: capacity_limit_record&.max_sessions,
      minimum: Deployment.minimum_workers,
      available: allocation.available,
      reserved: allocation.allocated,
      allocations: allocation.breakdown(viewer: current_user),
      reservations_paused: allocation.paused?,
      effective_limit: allocation.effective_limit,
      project_default: SessionAdmissionPolicy.scope_default("Project"),
      split: Deployment.saas?,
      trial_workers: (Billing::Trial::WORKERS if Billing::Trial.workers_fixed?(current_company)),
      can_manage: settings_policy.manage_capacity?,
      billed: Deployment.bills_capacity?
    }
  end
end
