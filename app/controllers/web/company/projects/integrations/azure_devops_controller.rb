# frozen_string_literal: true

class Web::Company::Projects::Integrations::AzureDevopsController < Web::Company::Projects::Integrations::ApplicationController
  connect_deadline only: %i[azure_devops_inspect azure_devops_connect azure_devops_federated_inspect
                            azure_devops_federated_connect]

  rescue_from AzureDevops::Error, AzureDevops::IntegrationService::ConfigurationError, with: :render_provider_error

  # Step one of Azure DevOps self-service onboarding: prove the caller
  # administers the organization, and show what it holds.
  #
  # The proof is a Microsoft sign-in (held server-side under `sign_in`) or a
  # personal access token, used inside this request and nowhere else — not
  # persisted, not logged, and not what the connection later runs on. It is
  # the proof that this company may bind this organization at all, which is the
  # one thing our application's own access cannot establish: with a
  # multi-tenant application the answer to "can we reach that organization" is
  # legitimately yes for every customer that installed us.
  def azure_devops_inspect
    result = azure_onboarding.inspect!(
      organization: params[:organization].to_s, admin: azure_admin_credential
    )

    render json: {
      organization: result.organization,
      tenantId: result.tenant_id,
      identity: result.identity,
      alreadyBound: result.already_bound,
      projects: result.projects.map { |p| { id: p[:id], name: p[:name] } }
    }
  end

  # Step two: entitle the application in the organization and record the
  # binding. Idempotent — reconnecting an organization already bound widens its
  # approved project list rather than duplicating it.
  def azure_devops_connect
    installation = azure_onboarding.complete!(
      organization: params[:organization].to_s, admin: azure_admin_credential, project_ids: params[:project_ids]
    )
    AzureDevops::AdminSignIn.release(params[:sign_in])

    render json: { installationId: installation.id, organization: installation.organization_slug,
                   projects: installation.allowed_project_ids }
  end

  # Connecting with the customer's OWN Entra app (workload identity federation),
  # in place of the shared application. No administrator credential is involved:
  # the token exchange itself proves the customer trusted this company's subject.
  # Inspect changes nothing; with project_ids it also reports the app's actual
  # permissions in those projects.
  def azure_devops_federated_inspect
    result = federated_onboarding.inspect!(
      organization: params[:organization].to_s, client_id: params[:client_id].to_s,
      project_ids: params[:project_ids].presence && federated_project_id_params
    )

    render json: {
      organization: result.organization,
      tenantId: result.tenant_id,
      alreadyBound: result.already_bound,
      movesFromSharedApp: result.moves_from_shared_app,
      projects: result.projects,
      permissions: result.permissions&.to_h
    }
  end

  def azure_devops_federated_connect
    installation = federated_onboarding.complete!(
      organization: params[:organization].to_s, client_id: params[:client_id].to_s,
      project_ids: federated_project_id_params
    )

    render json: { installationId: installation.id, organization: installation.organization_slug,
                   projects: installation.allowed_project_ids }
  end

  # The script the customer's Azure DevOps administrator runs once.
  def azure_devops_federated_script
    tenant = AzureDevops::TenantDiscovery.call(params[:organization].to_s)
    script = AzureDevops::SetupScript.new(
      organization: tenant.organization, tenant_id: tenant.tenant_id, client_id: params[:client_id].to_s,
      flavor: params[:flavor].presence || "contributors", service_hooks: params[:service_hooks].to_s != "false"
    )

    render json: { script: script.to_s }
  end

  # The Azure projects a connection's edit dialog offers (IntegrationService#available_projects).
  def azure_devops_projects
    render json: { projects: azure_integration_service.available_projects(azure_connection(params[:id])) }
  end

  private

  def azure_admin_credential
    return AzureDevops::AdminCredential.pat(params[:personal_access_token]) if params[:sign_in].blank?

    AzureDevops::AdminSignIn.fetch(params[:sign_in], user: current_user, organization: params[:organization]) ||
      raise(AzureDevops::NotAuthorized, "Your Microsoft sign-in has expired. Sign in again to continue.")
  end

  def azure_onboarding
    AzureDevops::Onboarding.new(company: current_company, actor: current_user)
  end

  def federated_onboarding
    AzureDevops::FederatedOnboarding.new(company: current_company, actor: current_user)
  end

  def federated_project_id_params
    Array(params[:project_ids]).map(&:to_s).compact_blank.uniq
  end
end
