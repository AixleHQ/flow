# frozen_string_literal: true

# The roles of a project's Cloud access integration (docs/design/google-integration.md §7.1, §8).
# Entered by hand: Flow holds no permission to list the customer's service accounts, and
# Verify is what proves one works.
class Web::Company::Projects::GoogleRolesController < Web::Company::Projects::ApplicationController
  def create
    role = connection!.google_roles.new(role_params.merge(created_by: current_user))
    save_and_redirect(role, "Google role #{role.name} added")
  end

  def update
    role = role!
    role.assign_attributes(role_params)
    save_and_redirect(role, "Google role #{role.name} saved")
  end

  def destroy
    role = role!
    role.destroy!
    redirect_to integrations_page, notice: "Google role #{role.name} removed"
  end

  def verify
    render json: GoogleAccess::Verifier.new(role: role!).call.to_h
  end

  private

  def role_params
    params.expect(google_role: [ :name, :workload_identity_provider, :service_account_email,
                                 :token_lifetime_seconds, { scopes: [] } ])
  end

  def save_and_redirect(role, notice)
    if role.save
      redirect_to integrations_page, notice: notice
    else
      redirect_to integrations_page, inertia: { errors: role.errors.to_hash(true).transform_values(&:first) }
    end
  end

  def connection!
    @connection ||= Integration.find_by!(project: current_project, provider: "cloud_access")
  end

  def role!
    connection!.google_roles.find(params[:id])
  end

  def integrations_page
    company_project_integrations_path(current_project)
  end
end
