# frozen_string_literal: true

# The Azure roles of a project's Cloud access integration (docs/design/cloud-access-integration.md
# §4). Entered by hand: Flow holds no permission to list the customer's Entra identities, and
# Verify is what proves one works.
class Web::Company::Projects::AzureRolesController < Web::Company::Projects::ApplicationController
  def create
    role = connection!.azure_roles.new(role_params.merge(created_by: current_user))
    save_and_redirect(role, "Azure role #{role.name} added")
  end

  def update
    role = role!
    role.assign_attributes(role_params)
    save_and_redirect(role, "Azure role #{role.name} saved")
  end

  def destroy
    role = role!
    role.destroy!
    redirect_to integrations_page, notice: "Azure role #{role.name} removed"
  end

  def verify
    render json: AzureAccess::Verifier.new(role: role!).call.to_h
  end

  private

  def role_params
    params.expect(azure_role: %i[name kind tenant_id client_id subscription_id token_lifetime_seconds allow_drafts])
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
    connection!.azure_roles.find(params[:id])
  end

  def integrations_page
    company_project_integrations_path(current_project)
  end
end
