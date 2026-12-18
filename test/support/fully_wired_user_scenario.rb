# frozen_string_literal: true

require_relative "template_catalog_helper"

# A user with a row behind every foreign key that reaches them: the tables that
# point at the user, and the tables that point at rows deleted along with them.
# Rows that outlive the user (history, authorship) belong to someone else's
# record — `heir`'s session, `heir`'s project — so a test can tell a nullified
# reference from a deleted row.
#
#   FullyWiredUserScenario.new(user:, company:, heir:).build
class FullyWiredUserScenario
  include FactoryBot::Syntax::Methods
  include TemplateCatalogHelper

  def initialize(user:, company:, heir:)
    @user = user
    @company = company
    @heir = heir
  end

  def build
    @project = create(:project, company: @company, owner: @heir)
    create(:project, company: @company, owner: @user)
    build_personal_data
    build_sign_ins
    build_board
    build_workflow
    build_company_records
    build_cloud_access
    build_pages
    build_agency
    self
  end

  private

  def build_personal_data
    @credential = create(:agent_credential, user: @user, company: @company)
    create(:company_membership, company: @company, invited_by: @user)
    create(:project_collaborator, project: @project, user: @user)
    create(:project_favorite, project: @project, user: @user)
    team = create(:project_team, project: @project, created_by: @user)
    create(:project_team_member, project_team: team, user: @user, added_by: @heir)
    create(:project_team_member, project_team: team, user: @heir, added_by: @user)
    OauthCredential.create!(owner: @user, provider: "sentry", status: :active, access_token: "at-mine", oauth_client: oauth_client)
    OauthCredential.create!(owner: @project, connected_by: @user, provider: "sentry", status: :active,
                            access_token: "at-project", oauth_client: oauth_client)
    build_notifications
  end

  def build_agency
    agency = create(:agency, created_by: @user)
    membership = create(:agency_membership, agency: agency, user: @user)
    create(:agency_membership, agency: agency, user: @heir, invited_by: @user)
    AgencyClientAssignment.create!(agency_membership: membership, company: @company)
    create(:agency_attachment, agency: agency, company: create(:company), approved_by: @user, ended_by: @user,
                               ends_at: Time.current, ended_reason: "released_by_agency")
    create(:agency_client_request, agency: agency, company: @company, requested_by: @user, answered_by: @user,
                                   approved_by: @user, state: "completed")
  end

  def build_notifications
    create(:notification, user: @user, company: @company, project: @project)
    create(:notification, user: @heir, company: @company, actor: @user)
    NotificationPreference.create!(user: @user, kind: "run.finished.trigger", enabled: true)
    NotificationProjectMute.create!(user: @user, project: @project)
    NotificationCompanyMute.create!(user: @user, company: @company)
  end

  def build_sign_ins
    provider = create(:identity_provider, company: @company)
    create(:user_identity, user: @user, identity_provider: provider)
    Auth::SessionService.record_proof(UserSession.start!(user: @user), provider)
    UserSession.start!(user: @heir, impersonator: @user)
    MagicLinkToken.issue!(@user)
    WebauthnCredential.create!(user: @user, external_id: "passkey-1", public_key: "public-key")
    ChatIdentity.create!(provider: "slack", workspace_id: "T1", external_user_id: "U1", user: @user,
                         proof: "slack_sign_in", linked_at: Time.current)
    YoutrackPairing.start!(instance_url: "https://acme.youtrack.cloud", project: @project, user: @user)
    build_mcp_app
  end

  def build_mcp_app
    client = MCPAuth::Client.new(client_id: "aocl_wired", kind: "dcr", name: "Wired", host: nil,
                                 redirect_uris: [ "http://localhost/cb" ])
    grant, = MCPAuthGrant.authorize!(user: @user, client: client, redirect_uri: "http://localhost/cb",
                                     code_challenge: "c" * 43, resource: nil, scope: "mcp", proof_provider_ids: [])
    MCPAuthToken.issue!(grant, "access")
  end

  def build_board
    @board = create(:board, project: @project)
    @column = create(:board_column, board: @board)
    task = create(:board_task, board_column: @column, assignee: @user, created_by: @user)
    BoardActivity.create!(project: @project, event_type: :task_created, actor: @user, actor_type: :human)
    ColumnTransition.create!(board_task: task, to_column: @column, actor: @user, actor_type: :human)
    BoardViewPreset.create!(project: @project, user: @user, name: "Mine", filters: { "state" => "active" })
    BoardVisit.record!(@user, @board)
    comment = create(:task_comment, board_task: task, author: @user)
    comment.mentions.create!(user: @user)
    comment.mentions.create!(user: @heir, resolved_by: @user, resolved_at: Time.current)
    create(:task_asset, board_task: task, author: @user, shared_by: @user)
    Gate.create!(board_task: task, creator: @user, gate_type: "github_checks_completed")
    create(:folder, path: "docs", scope: @project, created_by: @user)
  end

  def build_workflow
    workflow = create(:workflow, scope: @project, published_by: @user, published_at: Time.current)
    EntityVersion.create!(versionable: workflow, project_id: @project.id, company_id: @company.id, author: @user,
                          event: "created", source: "ui", number: 1)
    ColumnWorkflowBinding.create!(board_column: @column, workflow: workflow, created_by: @user)
    create(:trigger_binding, project: @project, workflow: workflow, created_by: @user)
    create(:trigger_event, actor: @user, event_type: "webhook.deploy", source: "webhook", project: @project,
                           company: @company)
    WebhookEndpoint.create_for_trigger!(project: @project, created_by: @user)
    create(:email_inbox, project: @project, created_by: @user)
    TemplateInstall.create!(project: @project, installed_by: @user, namespace: "aixle", slug: "starter", version: 1,
                            commit_sha: "abc123", package_digest: "digest", idempotency_key: "install-1")

    run = create(:workflow_run, :completed, workflow: workflow, project: @project, user: @user)
    create(:workflow_run, :failed, workflow: workflow, project: @project, user: @heir,
                                   failed_agent_credential: @credential)
    create(:workflow_run_asset, workflow_run: run, shared_by: @user)
    create(:terminal_session, :agent_session, user: @user, project: @project, state: "finished")
    build_github_identity
    build_pull_request_operation

    asset = create(:asset, scope: @project, created_by: @user, shared_by: @user)
    create(:asset_version, asset: asset, uploaded_by: @user)
  end

  # The user's consent, a token issued for them (deleted with them), and a token
  # issued in their session for someone else (kept, with the session user cleared).
  def build_github_identity
    create(:act_as_consent, :own, user: @user, project: @project)
    own_session = create(:terminal_session, :agent_session, user: @heir, project: @project, state: "finished")
    UserTokenIssuance.create!(terminal_session: own_session, company: @company, project: @project,
                              acting_for_user: @user, session_user: @heir, tool_name: "github_user_token",
                              provider: "github", token: "ghu_mine", target_login: "acme")
    UserTokenIssuance.create!(terminal_session: own_session, company: @company, project: @project,
                              acting_for_user: @heir, session_user: @user, tool_name: "github_user_token_for",
                              provider: "github", token: "ghu_heir", target_login: "acme")
  end

  def build_cloud_access
    integration = create(:integration, :cloud_access, company: @company, project: @project)
    build_aws_role(integration)
    build_google_role(integration)
    build_azure_role(integration)
  end

  # An AWS role the user added and an exchange made for them in someone else's session: both
  # outlive the user with the reference cleared.
  def build_aws_role(integration)
    role = create(:aws_oidc_role, integration: integration, created_by: @user)
    session = create(:terminal_session, :agent_session, user: @heir, project: @project, state: "finished")
    AwsOidcCredentialIssuance.create!(aws_oidc_role: role, project: @project, terminal_session: session, user: @user,
                                      role_name: role.name, role_arn: role.role_arn, subject: "workflow:1:step:1",
                                      jti: SecureRandom.uuid, access_key_id: "ASIAWIRED", expires_at: 1.hour.from_now,
                                      secrets: { secret_access_key: "s", session_token: "t" })
  end

  # The same for a Google role and a token vended for the user.
  def build_google_role(integration)
    role = create(:google_role, integration: integration, created_by: @user)
    session = create(:terminal_session, :agent_session, user: @heir, project: @project, state: "finished")
    GoogleCredentialIssuance.create!(google_role: role, project: @project, terminal_session: session, user: @user,
                                     role_name: role.name, kind: role.kind, account_email: role.account_email,
                                     scopes: role.scopes, subject: "workflow:1:step:1", jti: SecureRandom.uuid,
                                     access_token: "ya29.wired", expires_at: 1.hour.from_now)
  end

  # The same for an Azure role and an access token vended for the user.
  def build_azure_role(integration)
    role = create(:azure_role, integration: integration, created_by: @user)
    session = create(:terminal_session, :agent_session, user: @heir, project: @project, state: "finished")
    AzureCredentialIssuance.create!(azure_role: role, project: @project, terminal_session: session, user: @user,
                                    role_name: role.name, tenant_id: role.tenant_id, client_id: role.client_id,
                                    resource: "https://management.azure.com", subject: role.subject,
                                    jti: SecureRandom.uuid, credential: "eyJ.wired", expires_at: 1.hour.from_now)
  end

  # A page the user owns and made in someone else's project, its chat and a review they opened, closed and
  # gave feedback on: all outlive the user with the reference cleared.
  def build_pages
    page = create(:page, project: @project, owner: @user, created_by: @user)
    create(:page_message, page: page, user: @user)
    review = create(:page_review, page: page, requested_by: @user, closed_by: @user, state: "completed")
    create(:page_review_submission, page_review: review, user: @user)
  end

  # A pull-request write made as the user: the ledger row outlives them with the actor cleared.
  def build_pull_request_operation
    repository = create(:repository, scope: @project)
    PullRequestOperation.create!(integration: repository.integration, repository: repository, operation: "create",
                                 operation_key: "wired-1", request_digest: "digest", acting_user: @user)
  end

  def build_company_records
    @company.update!(created_by: @user)
    create(:integration, company: @company, connected_by: @user)
    runner = create(:runner, :manual, company: @company, created_by: @user)
    Runners::Infrastructure::Credentials::Tokens.mint_unbound_registration!(runner, created_by: @user)
    create(:runner_environment, runner: runner, created_by: @user)
    create(:azure_devops_installation, company: @company, approved_by: @user, approved_at: Time.current)
    create(:bitbucket_installation, :bound, company: @company, bound_by: @user)
    create(:billing_cancellation, company: @company, user: @user)
    create(:feedback_submission, company: @company, user: @user)
    create(:legal_acceptance, :terms_of_service, company: @company, user: @user)
    conversation = ChatChannelTestHelper.connect_chat_channel(company: @company)
    ChatChannelConnection.find_by!(chat_conversation: conversation, company: @company).update!(requested_by: @user)
    ChatConnectCode.issue!(project: @project, provider: "slack", user: @user, channel: "#deploys")
    flag = FeatureFlag.create!(key: "external_runners", enabled: true, updated_by: @user)
    flag.overrides.create!(company: @company, enabled: false, reason: "asked to wait", created_by: @user)
    # No shipped flag is project-scoped, so the row skips the scope validation.
    FeatureFlagProjectOverride.new(feature_flag: flag, project: @project, enabled: false,
                                   reason: "trial on one project", created_by: @user).save!(validate: false)
    create_catalog_template.update!(company: @company, namespace: CatalogTemplate.company_namespace(@company),
                                    published_by: @user, source_project: @project)
  end

  def oauth_client
    @oauth_client ||= OauthClient.create!(issuer: "https://sentry.io", client_id: "c", source: "static",
                                          authorization_endpoint: "https://sentry.io/a",
                                          token_endpoint: "https://sentry.io/t")
  end
end
