# frozen_string_literal: true

# Credential-vending endpoint for agent containers.
#
# The in-container `credential_process` helper posts here and pipes the response
# straight to the AWS SDK, so the body must be exactly the credential-process JSON
# document with nothing wrapped around it.
#
# Authenticated by a derived per-session key (CloudAuth::SessionKey), not by the
# session's mcp_key. Only a live session vends: a finished one must not be able to mint
# AWS credentials.
#
# Failures are logged here on purpose. The helper's own stderr is discarded by every
# SDK, so this log is the only place a broken connection is visible.
class CloudCredentialsController < ActionController::API
  include JsonErrorRendering

  # Set by `aixle-aws-creds --role <name>`: an AWS OIDC role of the session's step rather
  # than the company's Bedrock connection. A header and not a path, because the runner's
  # callback proxy forwards this route with no path below it.
  ROLE_HEADER = "X-Aixle-Aws-Role"
  # Set by `aixle-google-token --role <name>` (docs/design/google-integration.md §6.2).
  GOOGLE_ROLE_HEADER = "X-Aixle-Google-Role"
  # Set by `aixle-azure-token --role <name>`, with the resource of the access token it wants or
  # none for the signed assertion itself (docs/design/cloud-access-integration.md §4.2).
  AZURE_ROLE_HEADER = "X-Aixle-Azure-Role"
  AZURE_RESOURCE_HEADER = "X-Aixle-Azure-Resource"

  # What the container is told when the provider's own message stays in the log.
  MESSAGES = {
    "not_connected" => "No cloud account is connected.",
    "not_entitled" => "This step does not have that role.",
    "provider_error" => "The cloud provider did not issue credentials.",
    "reauthorization_required" => "The cloud connection must be signed in again."
  }.freeze

  def create
    session = TerminalSession.find_by(id: request.headers["X-Session-Id"])
    return unauthorized unless session&.active?
    return unauthorized unless CloudAuth::SessionKey.valid?(session, request.headers[CloudAuth::SessionKey::HEADER])
    return unauthorized unless session.owner_entitled?
    return vend_aws_oidc_role(session) if request.headers[ROLE_HEADER].present?
    return vend_google_role(session) if request.headers[GOOGLE_ROLE_HEADER].present?
    return vend_azure_role(session) if request.headers[AZURE_ROLE_HEADER].present?

    # An auth session must start with nothing connected. Vending a connection made earlier
    # would silently log the user in to the account they are trying to change, and the
    # connect step — which only appears when the helper reports nothing to vend — would never
    # show. A connection made DURING this session is different: that is the user finishing
    # the flow, and vending it is what lets the CLI's own verification pass first time.
    return withhold_preexisting(session) if withhold_from_auth_session?(session)

    # The credential is the session's company's, resolved by SessionCompany: a
    # multi-company user holds one connection per company and only the session names
    # which company is being billed for this container's tokens.
    credential = CloudAuth::CredentialLookup.for_session(session)
    raise CloudAuth::NotConnectedError, "no claude_code credential in this session's company" if credential.nil?

    render plain: CloudAuth::AwsCredentialVendor.new(credential: credential).to_credential_process_json,
           content_type: "application/json"
  rescue CloudAuth::ExpiredError, CloudAuth::InvalidRegistrationError => e
    fail_with(session, :unauthorized, "reauthorization_required", e)
  rescue CloudAuth::NotConnectedError => e
    # The helper only runs because something asked for AWS credentials — inside an auth
    # container that something is Claude Code's own Bedrock wizard executing
    # credential_process during verification. So this failure is the signal that the user
    # just chose Bedrock in the TUI, and it is what opens the connect step in the browser.
    request_cloud_connect(session)
    fail_with(session, :conflict, "not_connected", e)
  rescue CloudAuth::NotVendableError => e
    fail_with(session, :conflict, "not_connected", e)
  rescue CloudAuth::Error => e
    fail_with(session, :bad_gateway, "provider_error", e)
  end

  private

  def vend_aws_oidc_role(session)
    vendor = AwsOidc::CredentialVendor.new(session: session, role_name: request.headers[ROLE_HEADER])
    render plain: vendor.to_credential_process_json, content_type: "application/json"
  rescue AwsOidc::NotEntitledError => e
    fail_with(session, :forbidden, "not_entitled", e)
  rescue AwsOidc::Error => e
    fail_with(session, :bad_gateway, "aws_oidc_#{e.class.name.demodulize.underscore.delete_suffix('_error')}", e)
  end

  # Unlike the AWS SDK, which drops a credential_process's output on failure, the Google
  # helper prints this body to the agent, so it carries what to fix.
  def vend_google_role(session)
    vendor = GoogleAccess::TokenVendor.new(session: session, role_name: request.headers[GOOGLE_ROLE_HEADER])
    render plain: vendor.to_token_json, content_type: "application/json"
  rescue GoogleAccess::NotEntitledError => e
    fail_with(session, :forbidden, "not_entitled", e, message: e.message)
  rescue GoogleAccess::Error => e
    fail_with(session, :bad_gateway, "google_#{GoogleAccess::Explanation.failure_kind(e)}", e, message: e.message)
  end

  # Printed to the agent by the helper, like Google's, so it carries what to fix.
  def vend_azure_role(session)
    vendor = AzureAccess::CredentialVendor.new(session: session, role_name: request.headers[AZURE_ROLE_HEADER],
                                               resource: request.headers[AZURE_RESOURCE_HEADER])
    render plain: vendor.to_response_json, content_type: "application/json"
  rescue AzureAccess::NotEntitledError => e
    fail_with(session, :forbidden, "not_entitled", e, message: e.message)
  rescue AzureAccess::ResourceError => e
    fail_with(session, :unprocessable_content, "azure_resource", e, message: e.message)
  rescue AzureAccess::Error => e
    fail_with(session, :bad_gateway, "azure_#{AzureAccess::Explanation.failure_kind(e)}", e, message: e.message)
  end

  def unauthorized
    render_json_error(:unauthorized, "unauthenticated", "The session or its key is not valid.")
  end

  def withhold_from_auth_session?(session)
    return false unless session.auth_setup?

    credential = CloudAuth::CredentialLookup.for_session(session)
    return false if credential.nil?

    # Anything last written before this session opened predates it.
    credential.updated_at <= session.created_at
  end

  def withhold_preexisting(session)
    request_cloud_connect(session)
    Rails.logger.info("[CloudCredentials] session=#{session.id} withheld: pre-existing connection in an auth session")
    render_json_error(:conflict, "not_connected", MESSAGES.fetch("not_connected"))
  end

  # Saved through the model on purpose: its broadcasts_to is what wakes the browser. Set
  # once — the helper retries while it waits, and each write would otherwise be another
  # broadcast.
  def request_cloud_connect(session)
    return if session.metadata&.dig("cloud_connect_requested_at").present?

    session.change_jsonb!(:metadata, callbacks: true) do |doc|
      doc["cloud_connect_requested_at"] ||= Time.current.iso8601
    end
  end

  def fail_with(session, status, code, error, message: nil)
    Rails.logger.error(
      "[CloudCredentials] session=#{session&.id} #{code}: #{error.class.name.demodulize} #{error.message}"
    )
    render_json_error(status, code, message || MESSAGES.fetch(code, "AWS did not issue credentials for this role."))
  end
end
