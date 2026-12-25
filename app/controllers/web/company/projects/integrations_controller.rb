# frozen_string_literal: true

class Web::Company::Projects::IntegrationsController < Web::Company::Projects::ApplicationController
  include GithubConnectFlash

  AWS_OIDC_ACTIVITY_LIMIT = 20
  GOOGLE_ACTIVITY_LIMIT = 20
  AZURE_ACTIVITY_LIMIT = 20

  connect_deadline only: %i[create update test_connection azure_devops_inspect azure_devops_connect
                            azure_devops_federated_inspect azure_devops_federated_connect jira_inspect jira_projects]

  PROVIDER_ASSOCIATIONS = {
    [ { azure_devops_installation: :approved_by }, :azure_devops_subscriptions ] => :azure_devops?,
    bitbucket_installation: :bitbucket?,
    tracker_subscriptions: ->(integration) { integration.linear? || integration.youtrack? }
  }.freeze

  def index
    integrations = Integration.visible_for_project(current_project)
                              .includes(:connected_by).order(created_at: :desc).to_a
    preload_provider_associations(integrations)

    render inertia: "Projects/Integrations/IntegrationsPage", props: {
      project: project_props,
      integrations: integrations.map { |i| IntegrationResource.new(i).to_h },
      azure_devops: azure_devops_props(integrations),
      github: github_props,
      bitbucket: bitbucket_props,
      jira: { oauth_enabled: Jira::AppConfig.oauth_enabled? },
      gitlab: { oauth_enabled: Gitlab::AppConfig.oauth_enabled? },
      linear: { oauth_enabled: Linear::AppConfig.oauth_enabled? },
      youtrack: { enabled: true, marketplace_url: Youtrack::Config::MARKETPLACE_URL },
      slack: { enabled: Slack::Oauth.enabled? },
      teams: teams_props,
      insights: insights_props,
      cloud_access: cloud_access_props
    }
  end

  # Slack connects via OAuth (see #slack_oauth_start + Web::Integrations::SlackOauthController),
  # not this paste-credentials path.
  def create
    case params[:provider].to_s
    when "github" then create_github
    when "gitlab" then create_gitlab
    when "bitbucket" then create_bitbucket
    when "coder" then create_coder
    when "azure_devops" then create_azure_devops
    when "jira" then create_jira
    when "linear" then create_linear
    else
      redirect_to company_project_integrations_path(current_project), alert: "Unsupported provider: #{params[:provider]}"
    end
  end

  # Edits provider settings on an already-connected integration. Scoped with
  # `for_project` like #destroy: a company-wide integration is shared by every
  # project, so it is not editable from one project's page.
  def update
    integration = Integration.for_project(current_project).find(params[:id])

    # Each provider has its own editable part: Azure its operation profile and
    # a replacement PAT, Jira its projects, GitLab its token, Coder its token
    # or its pool settings.
    return share_chat_install(integration) if integration.slack? || integration.teams?
    return update_azure_devops(integration) if integration.azure_devops?
    return update_jira(integration) if integration.jira?
    return update_linear(integration) if integration.linear?
    return update_youtrack if integration.youtrack?
    return update_github_projects(integration) if integration.github? && params.key?(:github_project_ids)
    return update_gitlab(integration) if integration.gitlab?
    return replace_bitbucket_token(integration) if integration.bitbucket?
    return replace_coder_token(integration) if params.key?(:session_token)

    coder_service.update_settings(
      integration:      integration,
      default_template: params[:default_template],
      machine_prefix:   params[:machine_prefix],
      lock_ttl_minutes: params[:lock_ttl_minutes]
    )

    redirect_to company_project_integrations_path(current_project), notice: "Integration settings saved"
  rescue Coder::Errors::IntegrationConfigurationError, Coder::Errors::IntegrationConnectionError => e
    redirect_to company_project_integrations_path(current_project), alert: e.message
  end

  # The templates the stored token of a connected Coder integration can see, for its settings form.
  def coder_template_list
    integration = Integration.for_project(current_project).where(provider: :coder).find(params[:id])
    render json: { templates: coder_service.templates_of(integration) }
  rescue Coder::Errors::IntegrationConnectionError => e
    render_json_error(:unprocessable_content, e.code, e.message)
  end

  # The templates a Coder token can see, for the connect form's select. The token is not
  # saved yet, so the form sends the URL and the token it just collected.
  def coder_templates
    names = coder_service.templates(coder_url: params[:coder_url].to_s, session_token: params[:session_token].to_s)
    render json: { templates: names, suggestedPrefix: Coder::Interface.suggest_prefix(current_project.name) }
  rescue Coder::Errors::IntegrationConnectionError => e
    render_json_error(:unprocessable_content, e.code, e.message)
  end

  # A company-wide install (Slack) serves every project and has no page of its
  # own, so a company admin removes it from any of them.
  def destroy
    integration = Integration.visible_for_project(current_project).find(params[:id])
    # Insights forgets a connection only after revoking it there (InsightsController#disconnect).
    if integration.insights?
      return redirect_to company_project_integrations_path(current_project),
                         alert: "Disconnect Aixle Insights with its own Disconnect action"
    end
    # Removing the client must also revoke every person's grant at Google (GoogleWorkspace.remove!).
    if integration.google_workspace?
      return redirect_to company_project_integrations_path(current_project),
                         alert: "Remove Google Workspace in Company settings → Google Workspace"
    end
    if integration.project_id.nil? && !current_project_membership&.admin?
      return redirect_to company_project_integrations_path(current_project),
                         alert: "Only a company admin can remove a company-wide integration"
    end

    # A Coder integration is kept while a runner that is not deleted uses it, and while
    # a deleted runner still has an environment that is not gone (Integration).
    unless integration.destroy
      return redirect_to company_project_integrations_path(current_project),
                         alert: integration.errors.full_messages.to_sentence
    end

    redirect_to company_project_integrations_path(current_project), notice: "Integration removed"
  end

  # Re-verify a connection without changing anything at the provider. Used by the
  # card's "Test connection" and "Repair connection" buttons, which are the same
  # operation: repair keeps the integration id and its repository attachments.
  def test_connection
    integration = Integration.for_project(current_project).find(params[:id])
    build_service = {
      "azure_devops" => AzureDevops::IntegrationService.method(:new), "jira" => Jira::IntegrationService.method(:new),
      "linear" => Linear::IntegrationService.method(:new), "youtrack" => Youtrack::IntegrationService.method(:new),
      "github" => Github::IntegrationService.method(:new), "gitlab" => Gitlab::IntegrationService.method(:new),
      "bitbucket" => Bitbucket::IntegrationService.method(:new), "coder" => Coder::Interface.method(:integration_service)
    }[integration.provider.to_s]
    unless build_service
      return redirect_to company_project_integrations_path(current_project),
                         alert: "This integration has no connection test"
    end

    result = build_service.call(company: current_company, connected_by: current_user, project: current_project)
                          .test(integration)

    if result[:status] == :active
      redirect_to company_project_integrations_path(current_project),
                  (result[:warning] ? :alert : :notice) => result[:message] || "Connection verified"
    else
      redirect_to company_project_integrations_path(current_project),
                  alert: "Connection failed: #{result[:message]}"
    end
  end

  # Azure DevOps through "Sign in with Microsoft": an organization
  # administrator consents to Aixle's application at Microsoft, and comes back
  # to the connect dialog (Web::Integrations::AzureDevopsOauthController).
  # `integration_id` is set when the sign-in approves more projects for an
  # existing connection: the browser comes back to that connection's dialog.
  def azure_devops_sign_in
    integration = azure_connection(params[:integration_id]) if params[:integration_id].present?
    # allow_other_host: login.microsoftonline.com, built from deployment Settings.
    redirect_to AzureDevops::AdminSignIn.authorize_url(project: current_project, user: current_user,
                                                       organization: params[:organization].to_s,
                                                       integration_id: integration&.id),
                allow_other_host: true
  rescue AzureDevops::Error => e
    redirect_to company_project_integrations_path(current_project), alert: e.message
  end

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
  rescue AzureDevops::Error => e
    render_json_error(:unprocessable_content, e.code, e.message)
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
  rescue AzureDevops::Error => e
    render_json_error(:unprocessable_content, e.code, e.message)
  end

  # Connecting with the customer's OWN Entra app (workload identity federation),
  # in place of the three actions above. No administrator credential is involved:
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
  rescue AzureDevops::Error => e
    render_json_error(:unprocessable_content, e.code, e.message)
  end

  def azure_devops_federated_connect
    installation = federated_onboarding.complete!(
      organization: params[:organization].to_s, client_id: params[:client_id].to_s,
      project_ids: federated_project_id_params
    )

    render json: { installationId: installation.id, organization: installation.organization_slug,
                   projects: installation.allowed_project_ids }
  rescue AzureDevops::Error => e
    render_json_error(:unprocessable_content, e.code, e.message)
  end

  # The script the customer's Azure DevOps administrator runs once.
  def azure_devops_federated_script
    tenant = AzureDevops::TenantDiscovery.call(params[:organization].to_s)
    script = AzureDevops::SetupScript.new(
      organization: tenant.organization, tenant_id: tenant.tenant_id, client_id: params[:client_id].to_s,
      flavor: params[:flavor].presence || "contributors", service_hooks: params[:service_hooks].to_s != "false"
    )

    render json: { script: script.to_s }
  rescue AzureDevops::Error => e
    render_json_error(:unprocessable_content, e.code, e.message)
  end

  # The Azure projects a connection's edit dialog offers (IntegrationService#available_projects).
  def azure_devops_projects
    render json: { projects: azure_integration_service.available_projects(azure_connection(params[:id])) }
  rescue AzureDevops::Error, AzureDevops::IntegrationService::ConfigurationError => e
    render_json_error(:unprocessable_content, e.try(:code) || "validation_failed", e.message)
  end

  # A pending Teams connection and the link a Microsoft 365 administrator opens
  # to approve it. The link is shown once, here.
  def teams_connect
    unless Teams::Config.enabled?
      return redirect_to company_project_integrations_path(current_project),
                         alert: "Microsoft Teams is not configured on this Aixle installation"
    end

    return refuse_company_wide("Microsoft Teams") if company_wide_requested? && !company_admin?

    # An organization the company already approved needs no fresh admin sign-in
    # to serve another project (docs/design/shared-chat-workspaces.md §22).
    organization = company_wide_requested? ? "" : params[:organization].to_s.strip
    if organization.present?
      reused = Teams::Connection.reuse_for_project!(project: current_project, user: current_user,
                                                    organization: organization)
      if reused
        return redirect_to company_project_integrations_path(current_project),
                           notice: "Connected #{current_project.name} to #{reused.chat_workspace_name} — no new approval needed"
      end
    end

    _integration, token = Teams::Connection.start!(company: current_project.company, user: current_user,
                                                   project: company_wide_requested? ? nil : current_project)
    flash[:teams_approval_url] = Teams::Connection.approval_url(token)
    redirect_to company_project_integrations_path(current_project),
                notice: teams_link_notice(organization)
  end

  def teams_package
    Integration.visible_for_project(current_project).where(provider: "teams").find(params[:id])
    send_data Teams::AppPackage.zip, filename: Teams::AppPackage.filename, type: "application/zip"
  end

  # A pending connection's link is what connects the organization, so a
  # company-wide one is a company admin's to renew.
  def teams_link
    integration = Integration.visible_for_project(current_project).where(provider: "teams").find(params[:id])
    return refuse_company_wide("Microsoft Teams") if integration.project_id.nil? && !company_admin?

    flash[:teams_approval_url] = Teams::Connection.approval_url(Teams::Connection.renew_link!(integration))
    redirect_to company_project_integrations_path(current_project), notice: "A new approval link is ready"
  end

  # Kick off the Slack OAuth install for this project: redirect to Slack's consent
  # screen with a signed `state` that carries the project. Slack redirects back to
  # the deployment-wide callback (Web::Integrations::SlackOauthController#callback).
  def slack_oauth_start
    unless Slack::Oauth.enabled?
      return redirect_to company_project_integrations_path(current_project), alert: "Slack's app is not configured"
    end

    return refuse_company_wide("Slack") if company_wide_requested? && !company_admin?

    # allow_other_host: the target is Slack's hardcoded authorize URL built from
    # deployment Settings.slack.* — never user-supplied.
    redirect_to Slack::Oauth.authorize_url(project: current_project, user: current_user,
                                           company_wide: company_wide_requested?), allow_other_host: true
  end

  # Jira through Aixle's Atlassian OAuth app. A plain link, like Slack's: the
  # browser has to leave for Atlassian's consent screen.
  def jira_oauth_start
    unless Jira::AppConfig.oauth_enabled?
      return redirect_to company_project_integrations_path(current_project), alert: "Jira's OAuth app is not configured"
    end

    # allow_other_host: auth.atlassian.com, built from deployment Settings.
    redirect_to Jira::Oauth.authorize_url(project: current_project, user: current_user), allow_other_host: true
  end

  # What a service account's credential reaches on a site, before anything is
  # saved: the dialog shows the projects to pick from.
  def jira_inspect
    inspection = jira_service.inspect_service_account(
      site_url: params[:site_url].to_s, client_id: params[:client_id].to_s, client_secret: params[:client_secret].to_s
    )
    render json: { site: inspection.site, identity: inspection.identity.slice(:id, :name), projects: inspection.projects }
  rescue Jira::Error, Jira::IntegrationService::ConfigurationError => e
    render_json_error(:unprocessable_content, e.try(:code) || "validation_failed", e.message)
  end

  # The projects a Jira connection can see — the picker that finishes a 3LO
  # connection, or changes one.
  def jira_projects
    integration = Integration.for_project(current_project).where(provider: :jira).find(params[:id])
    render json: { projects: jira_service.available_projects(integration, cloud_id: params[:cloud_id].presence) }
  rescue Jira::Error, Jira::IntegrationService::ConfigurationError => e
    render_json_error(:unprocessable_content, e.try(:code) || "validation_failed", e.message)
  end

  # What a Jira admin enters as a system webhook for a service-account
  # connection. The secret is shown to the people who manage integrations and
  # never goes into settings, which every viewer of the page receives.
  def jira_webhook
    integration = Integration.for_project(current_project).where(provider: :jira).find(params[:id])
    unless integration.settings.to_h["auth_mode"] == "service_account"
      return render_json_error(:not_found, "not_service_account",
                               "Only a Jira connection made with a service account has a webhook to set up.")
    end

    subscription = Trackers::Jira::Subscriptions.new(integration).ensure!
    keys = Array(integration.settings.to_h["jira_projects"]).pluck("key").compact
    render json: {
      url: subscription.callback_url(Jira::AppConfig.webhook_base_url), secret: subscription.secret,
      events: [ "Issue: created", "Issue: updated", "Comment: created" ],
      jql: keys.any? ? "project IN (#{keys.join(', ')})" : nil, lastEventAt: subscription.last_event_at
    }
  end

  # Linear through Aixle's OAuth app, which a workspace admin installs.
  def linear_oauth_start
    unless Linear::AppConfig.oauth_enabled?
      return redirect_to company_project_integrations_path(current_project), alert: "Linear's OAuth app is not configured"
    end

    # allow_other_host: linear.app, built from deployment Settings.
    redirect_to Linear::Oauth.authorize_url(project: current_project, user: current_user), allow_other_host: true
  end

  # Who an API key acts as and the teams it can see, before anything is saved.
  def linear_inspect
    inspection = linear_service.inspect_api_key(api_key: params[:api_key].to_s)
    identity = inspection.identity
    render json: { identity: { id: identity[:id], name: identity[:name] }, organization: identity[:organization],
                   teams: inspection.teams }
  rescue Trackers::Error, Linear::IntegrationService::ConfigurationError => e
    render_json_error(:unprocessable_content, e.try(:code) || "validation_failed", e.message)
  end

  def gitlab_oauth_start
    unless Gitlab::AppConfig.oauth_enabled?
      return redirect_to company_project_integrations_path(current_project), alert: "GitLab's OAuth app is not configured"
    end

    # allow_other_host: the GitLab instance, built from deployment Settings.
    redirect_to Gitlab::Oauth.authorize_url(project: current_project, user: current_user), allow_other_host: true
  end

  # The projects a GitLab connection can track, and the ones it does.
  def gitlab_projects
    integration = Integration.for_project(current_project).where(provider: :gitlab).find(params[:id])
    render json: { projects: gitlab_service.available_projects(integration),
                   selected: Array(integration.settings.to_h["gitlab_trackers"]).map { |t| t.slice("id", "board_id") } }
  rescue Trackers::Error, Gitlab::IntegrationService::ConnectionError => e
    render_json_error(:unprocessable_content, e.try(:code) || "validation_failed", e.message)
  end

  def gitlab_boards
    integration = Integration.for_project(current_project).where(provider: :gitlab).find(params[:id])
    render json: { boards: gitlab_service.boards(integration, params[:gitlab_project_id].to_s) }
  rescue Trackers::Error => e
    render_json_error(:unprocessable_content, e.code, e.message)
  end

  # The teams a Linear connection can see — the picker that finishes an OAuth
  # connection, or changes one.
  def linear_teams
    integration = Integration.for_project(current_project).where(provider: :linear).find(params[:id])
    render json: { teams: linear_service.available_teams(integration) }
  rescue Trackers::Error, Linear::IntegrationService::ConfigurationError => e
    render_json_error(:unprocessable_content, e.try(:code) || "validation_failed", e.message)
  end

  # Starts a pairing bound to this project and sends the browser to the Aixle
  # Flow app on the instance, whose admin page asks a YouTrack admin to approve
  # it (docs/design/task-tracker-integrations.md §12, phase 5).
  def youtrack_connect
    url = Youtrack::Config.normalize_base_url(params[:instance_url].to_s)
    unless url&.start_with?("https://")
      return render_json_error(:unprocessable_content, "validation_failed",
                               "Enter the YouTrack URL, for example https://acme.youtrack.cloud")
    end

    pairing, secret = YoutrackPairing.start!(instance_url: url, project: current_project, user: current_user)
    render json: { redirect_url: Youtrack::Config.connect_url(url, pairing.public_id, secret) }
  end

  # The organization projects a GitHub App connection can put on the Trackers
  # page, and the ones it already covers.
  def github_projects
    integration = Integration.for_project(current_project).where(provider: :github).find(params[:id])
    render json: { projects: github_service.available_projects(integration),
                   selected: Array(integration.settings.to_h["github_projects"]).pluck("id") }
  rescue Trackers::Error, Github::IntegrationService::ConfigurationError => e
    render_json_error(:unprocessable_content, e.try(:code) || "validation_failed", e.message)
  end

  # Kick off a GitHub App installation for this project. The GitHub App "Setup URL"
  # is app-wide, so we carry the originating project in a SIGNED `state` (Oauth::State:
  # signed + 10-min TTL + single-use nonce + user pinning) instead of the old
  # plaintext `project:<id>` (replayable, forgeable — oauth-unification §7). GitHub
  # echoes `state` back to the deployment-wide callback (GithubSetupController).
  def github_app_install
    unless Github::TokenService.app_configured?
      redirect_to company_project_integrations_path(current_project), alert: "GitHub App is not configured"
      return
    end

    state = Oauth::State.encode(
      owner_type: "Project",
      owner_id: current_project.id,
      user_id: current_user.id,
      return_to: company_project_integrations_path(current_project),
      code_verifier: nil,          # GitHub App setup has no PKCE code exchange
      provider: "github_setup"
    )
    # allow_other_host: github.com install URL built from deployment Settings — never user-supplied.
    redirect_to "https://github.com/apps/#{Settings.github.app_slug}/installations/new?state=#{CGI.escape(state)}",
                allow_other_host: true
  end

  # For a member who cannot install or configure the App on the organization:
  # GitHub's authorization of the App comes back to GithubSetupController with
  # a code, which lists the installations they can see.
  def github_app_link
    unless github_link_available?
      redirect_to company_project_integrations_path(current_project),
                  alert: "Linking an installed GitHub App is not available on this deployment"
      return
    end

    state = Oauth::State.encode(
      owner_type: "Project", owner_id: current_project.id, user_id: current_user.id,
      return_to: company_project_integrations_path(current_project), code_verifier: nil,
      provider: "github_setup", context: { "mode" => "link" }
    )
    redirect_uri = company_integrations_github_setup_url(protocol: Settings.protocol, host: Settings.domain)
    # allow_other_host: github.com, built from deployment Settings — never user-supplied.
    redirect_to Github::InstallationOwnership.authorize_url(redirect_uri: redirect_uri, state: state),
                allow_other_host: true
  end

  # The installation picked from the ones GitHub listed for this person.
  def github_app_link_pick
    choices = Github::InstallationChoices.take(user: current_user, project: current_project)
    installation_id = choices.pluck("id").find { |id| id == params[:installation_id].to_i }
    unless installation_id
      redirect_to company_project_integrations_path(current_project),
                  alert: "The list of installations expired — link the GitHub App again."
      return
    end

    integration = github_service.create(installation_id: installation_id,
                                        ownership: Github::InstallationOwnership.new(installations: choices))
    redirect_to company_project_integrations_path(current_project), **github_connect_flash(integration)
  end

  private

  # Everything the Cloud access dialog needs to generate each cloud's trust setup and show what
  # used it (docs/design/cloud-access-integration.md). Nothing in it is a secret. Each cloud's
  # part repeats the connection's id, issuer and workflows so its tab stands on its own.
  def cloud_access_props
    connection = Integration.find_by(project: current_project, provider: "cloud_access")
    {
      can_manage: Web::Company::Projects::CloudAccessPolicy.new(policy_context, current_project).manage?,
      connection: connection && {
        id: connection.id,
        status: connection.status,
        issuer_url: OidcIssuer.integration_url(connection),
        aws: aws_oidc_connection_props(connection),
        google: google_connection_props(connection),
        azure: azure_cloud_props(connection)
      }
    }
  end

  def aws_oidc_connection_props(connection)
    {
      id: connection.id,
      status: connection.status,
      issuer_url: OidcIssuer.integration_url(connection),
      audience: AwsOidc::Token::AUDIENCE,
      verify_subject: OidcIssuer::Subject.for_verify(connection),
      roles: connection.aws_oidc_roles.order(:name).map do |role|
        role.slice(:id, :name, :role_arn, :region, :session_duration_seconds).merge(account_id: role.account_id)
      end,
      workflows: current_project.workflows.active.not_drafts.order(:name).map { |w| w.slice(:id, :name) },
      activity: aws_oidc_activity
    }
  end

  def aws_oidc_activity
    AwsOidcCredentialIssuance.where(project: current_project)
                             .includes(:user, step_run: [ :step, { workflow_run: :workflow } ])
                             .order(created_at: :desc).limit(AWS_OIDC_ACTIVITY_LIMIT).map do |issuance|
      step_run = issuance.step_run
      {
        id: issuance.id, created_at: issuance.created_at.iso8601, role_name: issuance.role_name,
        subject: issuance.subject, user_name: issuance.user&.name,
        workflow_name: step_run&.workflow_run&.workflow&.name, step_name: step_run&.step&.name,
        workflow_run_id: step_run&.workflow_run_id
      }
    end
  end

  def google_connection_props(connection)
    {
      id: connection.id,
      status: connection.status,
      issuer_url: OidcIssuer.integration_url(connection),
      attribute_mapping: GoogleAccess::Token::ATTRIBUTE_MAPPING,
      verify_subject: OidcIssuer::Subject.for_verify(connection),
      roles: connection.google_roles.order(:name).map do |role|
        role.slice(:id, :name, :kind, :workload_identity_provider, :service_account_email, :scopes,
                   :token_lifetime_seconds).merge(account_email: role.account_email)
      end,
      workflows: current_project.workflows.active.not_drafts.order(:name).map { |w| w.slice(:id, :name) },
      activity: google_activity
    }
  end

  def azure_cloud_props(connection)
    {
      id: connection.id,
      status: connection.status,
      issuer_url: OidcIssuer.integration_url(connection),
      audience: AzureRole::AUDIENCE,
      roles: connection.azure_roles.order(:name).map do |role|
        role.slice(:id, :name, :kind, :tenant_id, :client_id, :subscription_id, :token_lifetime_seconds,
                   :allow_drafts).merge(subject: role.subject)
      end,
      activity: azure_activity
    }
  end

  def azure_activity
    AzureCredentialIssuance.where(project: current_project)
                           .includes(:user, step_run: [ :step, { workflow_run: :workflow } ])
                           .order(created_at: :desc).limit(AZURE_ACTIVITY_LIMIT).map do |issuance|
      step_run = issuance.step_run
      {
        id: issuance.id, created_at: issuance.created_at.iso8601, role_name: issuance.role_name,
        client_id: issuance.client_id, resource: issuance.resource, user_name: issuance.user&.name,
        workflow_name: step_run&.workflow_run&.workflow&.name, step_name: step_run&.step&.name,
        workflow_run_id: step_run&.workflow_run_id
      }
    end
  end

  def google_activity
    GoogleCredentialIssuance.where(project: current_project)
                            .includes(:user, step_run: [ :step, { workflow_run: :workflow } ])
                            .order(created_at: :desc).limit(GOOGLE_ACTIVITY_LIMIT).map do |issuance|
      step_run = issuance.step_run
      {
        id: issuance.id, created_at: issuance.created_at.iso8601, role_name: issuance.role_name,
        account_email: issuance.account_email, subject: issuance.subject, user_name: issuance.user&.name,
        workflow_name: step_run&.workflow_run&.workflow&.name, step_name: step_run&.step&.name,
        workflow_run_id: step_run&.workflow_run_id
      }
    end
  end

  # The company's Aixle Insights connection is a row of the list; this is what its actions
  # (Web::Company::Projects::InsightsController) need: the connection, never its secret, and
  # this project's switch and mapping.
  def insights_props
    return { enabled: false } unless Insights::Config.enabled?

    connection = Integration.find_by(company_id: current_project.company_id, project_id: nil, provider: "insights")
    policy = Web::Company::Projects::InsightsPolicy.new(policy_context, current_project)
    settings = current_project.insights_settings
    {
      enabled: true,
      connection: connection && {
        status: connection.status,
        organization_name: connection.credentials_data_for_display["organization_name"],
        connected_at: connection.created_at.iso8601
      },
      project: { export: settings["export"], insights_project_id: settings["project_id"] },
      can_connect: policy.connect?,
      can_manage: policy.update?,
      delivery: insights_delivery
    }
  end

  # What of this project is still on its way to Insights, and why the last batch that did
  # not arrive did not.
  def insights_delivery
    batches = current_project.insights_otlp_batches
    pending = batches.where(state: "pending")
    {
      pending: pending.count,
      oldest_pending_at: pending.minimum(:created_at)&.iso8601,
      failed: batches.where(state: "failed").count,
      last_error: batches.where.not(last_error: nil).order(updated_at: :desc).pick(:last_error)
    }
  end

  # A Slack or Teams connection serves the whole company unless it is asked for
  # this project only.
  def company_wide_requested?
    params[:scope].to_s != "project"
  end

  def company_admin? = current_user.admin_of?(current_project.company)

  def refuse_company_wide(label)
    redirect_to company_project_integrations_path(current_project),
                alert: "Only a company admin can connect #{label} for the whole company. Connect it for this project instead."
  end

  # The one change a project's Slack or Teams connection takes: serving every
  # project of the company. Nothing narrows it back, because other projects'
  # triggers would then lose it.
  def share_chat_install(integration)
    unless params[:scope].to_s == "company" && company_admin?
      return redirect_to company_project_integrations_path(current_project),
                         alert: "Only a company admin can share #{integration.name} with the whole company"
    end
    if company_wide_peer_exists?(integration)
      return redirect_to company_project_integrations_path(current_project),
                         alert: "#{integration.chat_workspace_name} already serves every project of " \
                                "#{current_project.company.name}. Remove this project's connection instead."
    end

    integration.update!(project: nil)
    redirect_to company_project_integrations_path(current_project),
                notice: "#{integration.name} now serves every project of #{current_project.company.name}"
  end

  # Two company-wide installs of one workspace would hear every message twice, so
  # a project install is not widened when the company already runs one.
  def company_wide_peer_exists?(integration)
    return false if integration.chat_workspace_id.nil?

    integration.company.integrations.active
               .where(provider: integration.provider, project_id: nil, chat_workspace_id: integration.chat_workspace_id)
               .where.not(id: integration.id).exists?
  end

  # Only some providers' rows read each association; preloading it for every row
  # is an unused eager load (Bullet) on a page without those providers.
  def preload_provider_associations(integrations)
    PROVIDER_ASSOCIATIONS.each do |association, reads|
      records = integrations.select(&reads)
      ActiveRecord::Associations::Preloader.new(records: records, associations: association).call if records.any?
    end
  end

  # GitHub connects two ways. The App path arrives on GitHub's post-install
  # redirect (GithubSetupController); the PAT path posts a token pasted into the
  # dialog. Which credential is read is decided by the declared mode, never by
  # which parameter happens to be present — switching mode in the dialog must
  # not be able to submit the other path's credential.
  #
  # A rejected token answers with an Inertia validation error rather than a
  # flash alert, so the dialog can keep itself open and show why against the
  # field: a redirect-with-alert would close it and lose what was typed.
  def create_github
    service = Github::IntegrationService.new(
      company: current_company, connected_by: current_user, project: current_project
    )

    if params[:auth_mode].to_s == "pat"
      integration = service.create_with_pat(personal_access_token: params[:personal_access_token].to_s)

      if integration.persisted? && integration.active?
        return redirect_to company_project_integrations_path(current_project),
                           notice: "GitHub connected as #{integration.name}"
      end

      return redirect_to company_project_integrations_path(current_project),
                         inertia: { errors: {
                           personal_access_token: integration.settings&.dig("error") || "Failed to connect GitHub"
                         } }
    end

    redirect_to company_project_integrations_path(current_project),
                alert: "The GitHub App connects through its install on GitHub — choose Connect → GitHub"
  end

  # Whether the GitHub App path can be walked on this deployment at all.
  #
  # The dialog offers both modes regardless — the point of PAT mode is that it
  # works where no App exists — but an App button that can only ever redirect to
  # "GitHub App is not configured" is worse than one that says so up front, and
  # on such a deployment the dialog opens on the path that works.
  def github_props
    {
      app_configured: Github::TokenService.app_configured?,
      link_available: github_link_available?,
      link_choices: params[:github_link] == "choose" ? github_link_choices : []
    }
  end

  def github_link_choices
    Github::InstallationChoices.read(user: current_user, project: current_project).map { |choice| choice.except("reach") }
  end

  # Needs GitHub to list a person's installations, which only the installation
  # check's OAuth setup provides (its Redirect URI is registered on the App).
  def github_link_available?
    Github::TokenService.app_configured? && Github::InstallationOwnership.enforced?
  end

  # Deliberately not the organizations the company approved: the person names the
  # one they mean in the connect dialog (Teams::Connection.reuse_for_project!).
  def teams_props
    { enabled: Teams::Config.enabled? }
  end

  def teams_link_notice(organization)
    return "Send the approval link to your Microsoft 365 administrator" if organization.blank?

    "#{current_project.company.name} has not approved #{organization} yet — send the approval link to its Microsoft 365 administrator"
  end

  # Whether the page may offer Azure DevOps at all, and nothing else.
  #
  # It deliberately does NOT list the organizations this company is bound to.
  # Enumerating them told every project member which Azure organizations the
  # company works with, and it bought nothing: the user types the organization
  # they mean, and the server resolves it against this company's own bindings.
  # What is not listed cannot be browsed.
  # `client_id` is deliberately included. It is not a secret — Microsoft
  # publishes it in every authorization URL — and it is the one value a customer
  # needs before they can connect at all: `az ad sp create --id <it>` in their
  # own Entra directory. Documentation cannot carry it, because it differs
  # between the hosted deployment and every self-hosted one; the dialog knows
  # which deployment this is.
  #
  # `connections` is what Azure granted each Azure connection on this page, as
  # far as Flow can know it (azure_connection_props).
  def azure_devops_props(integrations)
    return { enabled: false } unless AzureDevops::AppConfig.enabled?

    shared_app = AzureDevops::AppConfig.default_app_usable?
    props = { enabled: true,
              pat_mode_enabled: AzureDevops::AppConfig.pat_mode_enabled?,
              shared_app_enabled: shared_app,
              client_id: shared_app ? AzureDevops::AppConfig.fetch("default").client_id : nil,
              webhooks_enabled: AzureDevops::AppConfig.webhooks_enabled?,
              connections: integrations.select(&:azure_devops?).to_h { |i| [ i.id.to_s, azure_connection_props(i) ] } }
    return props unless AzureDevops::FederationConfig.enabled?

    # What the customer enters in the federated credential of their own app. The
    # subject names THIS company; none of it is secret.
    props.merge(federation: {
                  issuer_url: AzureDevops::FederationConfig.issuer_url,
                  audience: AzureDevops::FederationConfig.audience,
                  subject: AzureDevops::FederatedSubject.for(current_company)
                })
  end

  # Only what Flow recorded, never a guess. A shared-app installation means
  # onboarding gave Aixle's application a Basic access level and made it a
  # Contributor in each approved project, then saw it read them. A federated one
  # has whatever the customer's administrator granted their own app, which Flow
  # did not do and does not store; Test connection checks it. Whether the Service
  # Hooks permission took shows only in the hooks the application then managed
  # to create, so those are listed with their state.
  def azure_connection_props(integration)
    installation = integration.azure_devops_installation if integration.azure_service_principal?
    hooks = integration.azure_devops_subscriptions.select { |s| integration.azure_project_selected?(s.azure_project_id) }
    { credential_kind: installation&.credential_kind&.to_s,
      client_id: installation&.federated? ? installation.client_id : nil,
      approved_by: installation&.approved_by&.name, approved_at: installation&.approved_at&.iso8601,
      service_hooks: hooks.map do |s|
        { project_id: s.azure_project_id, event_type: s.event_type, status: s.status.to_s, error_code: s.error_code }
      end }
  end

  # Array of strings, whatever shape the parameter arrives in. An
  # ActionController::Parameters hash responds to neither to_ary nor to_a, so
  # `Array()` would wrap it whole and stringify it into junk.
  def capability_params
    raw = params[:enabled_capabilities]
    case raw
    when ActionController::Parameters then raw.values.map(&:to_s)
    when Array then raw.map(&:to_s)
    when nil then []
    else [ raw.to_s ]
    end
  end

  # A refused token answers with an Inertia validation error, like GitHub's
  # token path, so the dialog stays open and says why.
  def create_gitlab
    integration = gitlab_service.create(personal_access_token: params[:personal_access_token].to_s)
    redirect_to company_project_integrations_path(current_project), notice: "GitLab connected as #{integration.name}"
  rescue Gitlab::IntegrationService::ConnectionError => e
    redirect_to company_project_integrations_path(current_project),
                inertia: { errors: { personal_access_token: e.message } }
  end

  # A pending sign-in finishes with its group; a connection changes its
  # tracked projects, or replaces its pasted token.
  def update_gitlab(integration)
    if params[:gitlab_group_id].present?
      integration = gitlab_service.create_service_account(integration, group_id: params[:gitlab_group_id].to_s)
      return redirect_to company_project_integrations_path(current_project), notice: "#{integration.name} connected as #{integration.settings['gitlab_username']}"
    end
    return replace_gitlab_token(integration) unless params.key?(:gitlab_trackers)

    trackers = Array(params[:gitlab_trackers]).map { |t| t.permit(:project_id, :board_id).to_h }
    integration = gitlab_service.configure_trackers(integration, trackers: trackers)
    redirect_to company_project_integrations_path(current_project), notice: "#{integration.name} saved"
  rescue Gitlab::IntegrationService::ConnectionError => e
    redirect_to company_project_integrations_path(current_project), alert: "GitLab: #{e.message}"
  end

  def replace_gitlab_token(integration)
    integration = gitlab_service.replace_token(integration, personal_access_token: params[:personal_access_token].to_s)
    redirect_to company_project_integrations_path(current_project), notice: "Token replaced on #{integration.name}"
  rescue Gitlab::IntegrationService::ConnectionError => e
    redirect_to company_project_integrations_path(current_project),
                inertia: { errors: { personal_access_token: e.message } }
  end

  # The workspace error goes on the workspace field, everything else on the
  # token, so the dialog stays open and points at what to fix.
  def create_bitbucket
    integration = bitbucket_service.create(workspace: params[:workspace].to_s, token: params[:token].to_s)
    redirect_to company_project_integrations_path(current_project), notice: "Bitbucket connected to #{integration.name}"
  rescue Bitbucket::IntegrationService::ConnectionError => e
    redirect_to company_project_integrations_path(current_project), inertia: { errors: { bitbucket_field(e) => e.message } }
  end

  def replace_bitbucket_token(integration)
    integration = bitbucket_service.replace_token(integration, token: params[:token].to_s)
    redirect_to company_project_integrations_path(current_project), notice: "Token replaced on #{integration.name}"
  rescue Bitbucket::IntegrationService::ConnectionError => e
    redirect_to company_project_integrations_path(current_project), inertia: { errors: { token: e.message } }
  end

  def bitbucket_field(error) = error.code == "invalid_workspace" ? :workspace : :token

  def bitbucket_service
    Bitbucket::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  # The install link is shown only where it leads somewhere: a deployment with
  # no registered Forge app offers the token path alone.
  def bitbucket_props
    enabled = Bitbucket::AppConfig.app_mode_enabled?
    { app_mode_enabled: enabled, install_url: (Bitbucket::AppConfig.forge_install_url if enabled) }
  end

  def create_coder
    integration = coder_service.create(
      coder_url:        params[:coder_url].to_s,
      session_token:    params[:session_token].to_s,
      default_template: params[:default_template].presence,
      machine_prefix:   params[:machine_prefix].presence,
      lock_ttl_minutes: params[:lock_ttl_minutes].presence
    )
    redirect_to company_project_integrations_path(current_project), notice: "#{integration.name} connected"
  rescue Coder::Errors::IntegrationConnectionError => e
    redirect_to company_project_integrations_path(current_project), inertia: { errors: { coder: e.message } }
  end

  def replace_coder_token(integration)
    integration = coder_service.replace_token(integration, session_token: params[:session_token].to_s)
    redirect_to company_project_integrations_path(current_project), notice: "Token replaced on #{integration.name}"
  rescue Coder::Errors::IntegrationConnectionError => e
    redirect_to company_project_integrations_path(current_project), inertia: { errors: { session_token: e.message } }
  end

  def gitlab_service
    Gitlab::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def coder_service
    Coder::Interface.integration_service(company: current_company, connected_by: current_user, project: current_project)
  end

  def github_service
    Github::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def update_github_projects(integration)
    github_service.configure_projects(integration, project_ids: Array(params[:github_project_ids]))
    redirect_to company_project_integrations_path(current_project), notice: "GitHub projects saved"
  rescue Trackers::Error, Github::IntegrationService::ConfigurationError => e
    redirect_to company_project_integrations_path(current_project), alert: "GitHub Projects: #{e.message}"
  end

  def linear_service
    Linear::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def create_linear
    integration = linear_service.connect_api_key(
      api_key: params[:api_key].to_s, team_ids: Array(params[:team_ids]), dedicated_identity: params[:dedicated_identity]
    )
    redirect_to company_project_integrations_path(current_project), notice: "#{integration.name} connected"
  rescue Trackers::Error, Linear::IntegrationService::ConfigurationError => e
    redirect_to company_project_integrations_path(current_project), alert: "Linear connection failed: #{e.message}"
  end

  # The teams, and for an API key whether its account is kept for Aixle. The
  # key itself is replaced by connecting again, which verifies it.
  def update_linear(integration)
    integration = linear_service.configure(
      integration, team_ids: Array(params[:team_ids]),
                   dedicated_identity: params.key?(:dedicated_identity) ? params[:dedicated_identity] : nil
    )
    redirect_to company_project_integrations_path(current_project), notice: "#{integration.name} saved"
  rescue Trackers::Error, Linear::IntegrationService::ConfigurationError => e
    redirect_to company_project_integrations_path(current_project), alert: "Linear: #{e.message}"
  end

  # A YouTrack connection's projects and token are managed in the Aixle Flow
  # app, which provisions them; there is nothing to edit from here.
  def update_youtrack
    redirect_to company_project_integrations_path(current_project),
                alert: "YouTrack projects are chosen in the Aixle Flow app: connect again from YouTrack to change them"
  end

  def jira_service
    Jira::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def create_jira
    integration = jira_service.connect_service_account(
      site_url: params[:site_url].to_s, client_id: params[:client_id].to_s, client_secret: params[:client_secret].to_s,
      project_ids: jira_project_id_params
    )
    redirect_to company_project_integrations_path(current_project), notice: "#{integration.name} connected"
  rescue Jira::Error, Jira::IntegrationService::ConfigurationError => e
    redirect_to company_project_integrations_path(current_project), alert: "Jira connection failed: #{e.message}"
  end

  # The site (a 3LO grant's pick) and the projects. The credential itself is
  # replaced by reconnecting, which verifies it.
  def update_jira(integration)
    integration = jira_service.configure(
      integration, project_ids: jira_project_id_params, cloud_id: params[:cloud_id].presence,
                   dedicated_identity: params.key?(:dedicated_identity) ? params[:dedicated_identity] : nil
    )
    redirect_to company_project_integrations_path(current_project), notice: "#{integration.name} saved"
  rescue Jira::Error, Jira::IntegrationService::ConfigurationError => e
    redirect_to company_project_integrations_path(current_project), alert: "Jira: #{e.message}"
  end

  def jira_project_id_params
    Array(params[:project_ids]).map(&:to_s).compact_blank.uniq
  end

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

  def create_azure_devops
    service = azure_integration_service

    integration =
      if params[:auth_mode].to_s == "pat"
        service.create_with_pat(
          organization_slug: params[:organization_slug].to_s,
          azure_project_ids: azure_project_id_params,
          azure_project_names: azure_project_name_params,
          personal_access_token: params[:personal_access_token].to_s,
          enabled_capabilities: params.key?(:enabled_capabilities) ? capability_params : nil
        )
      else
        service.create_with_installation(
          installation_id: params[:azure_devops_installation_id],
          azure_project_ids: azure_project_id_params,
          azure_project_names: azure_project_name_params,
          enabled_capabilities: params.key?(:enabled_capabilities) ? capability_params : nil
        )
      end

    redirect_to company_project_integrations_path(current_project),
                notice: "Azure DevOps connected as #{integration.name}"
  rescue AzureDevops::IntegrationService::ConfigurationError => e
    redirect_to company_project_integrations_path(current_project), alert: e.message
  end

  # Accepts the list, and the single value connections were created with before
  # it — a browser tab left open across the deploy still posts the old shape.
  def azure_project_id_params
    ids = params[:azure_project_ids].presence || params[:azure_project_id]
    Array(ids).map(&:to_s).reject(&:blank?).uniq
  end

  # Display names only; IntegrationService intersects them with the ids it
  # actually approved, so nothing here reaches settings unchecked.
  def azure_project_name_params
    names = params[:azure_project_names]
    return {} unless names.respond_to?(:to_unsafe_h) || names.is_a?(Hash)

    (names.respond_to?(:to_unsafe_h) ? names.to_unsafe_h : names).to_h
  end

  # Editable on an Azure connection: its Azure projects, the operation profile,
  # and a replacement PAT. The organization is deliberately not editable —
  # changing it would silently re-point existing repository and work-item
  # references at a different target, so that is a new connection.
  #
  # A refused project change answers with an Inertia validation error, so the
  # edit dialog stays open and says why.
  def update_azure_devops(integration)
    service = azure_integration_service

    if params[:personal_access_token].present?
      service.replace_pat(integration, personal_access_token: params[:personal_access_token].to_s)
    end

    if params.key?(:azure_project_ids)
      begin
        change = service.update_projects(integration, azure_project_ids: azure_project_id_params)
      rescue AzureDevops::IntegrationService::ConfigurationError, AzureDevops::Error => e
        return redirect_to company_project_integrations_path(current_project),
                           inertia: { errors: { azure_project_ids: e.message } }
      end
    end

    # `key?`, not `present?`: unticking every box submits an empty list, and
    # treating that as "said nothing" silently kept the old set — the one edit a
    # user makes to revoke everything was the one that did not work.
    if params.key?(:enabled_capabilities)
      integration.settings = integration.settings.to_h.merge(
        "enabled_capabilities" => AzureDevops::IntegrationService.sanitize_capabilities(
          capability_params
        )
      )
      integration.save!
    end

    hooks = change&.dig(:service_hooks)
    if hooks.present? && hooks[:undelivered] != []
      return redirect_to company_project_integrations_path(current_project),
                         alert: "Integration settings saved, but not every Service Hook of the added projects is " \
                                "in place. Test connection names them and retries."
    end

    redirect_to company_project_integrations_path(current_project), notice: "Integration settings saved"
  rescue AzureDevops::IntegrationService::ConfigurationError, AzureDevops::Error => e
    redirect_to company_project_integrations_path(current_project), alert: e.message
  end

  def azure_integration_service
    AzureDevops::IntegrationService.new(company: current_company, connected_by: current_user, project: current_project)
  end

  def azure_connection(id)
    Integration.for_project(current_project).where(provider: :azure_devops).find(id)
  end
end
