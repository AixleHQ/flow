# frozen_string_literal: true

# Credential-vending endpoint for the in-container git credential helper, for
# GitHub, GitLab and Bitbucket repositories (Azure has its own, AzureGitCredentialsController,
# which this mirrors). Nothing is stored in the checkout — a token in the remote URL
# would sit in .git/config, in `ps` and in the session log — so each git operation
# asks here.
#
# Authenticated by a derived per-session key (GitCredentials::SessionKey). Only a
# live session whose owner is still entitled vends, and only for a repository
# attached to that session, at that repository's own URL.
class GitCredentialsController < ActionController::API
  include JsonErrorRendering

  def create
    session = TerminalSession.find_by(id: request.headers["X-Session-Id"])
    return unauthorized unless session&.active?
    return unauthorized unless GitCredentials::SessionKey.valid?(session, request.headers[GitCredentials::SessionKey::HEADER])
    return unauthorized unless session.owner_entitled?

    credential = GitCredentials::Vendor.new(session).vend!(repository_id: params[:repository_id], requested_url: params[:url])

    response.set_header("Cache-Control", "no-store")
    render json: credential.to_h, content_type: "application/json"
  rescue GitCredentials::Vendor::NotAuthorized => e
    Rails.logger.warn("[GitCredentials] session=#{session&.id} repository=#{params[:repository_id]} denied: #{e.message}")
    render_json_error(:forbidden, "not_authorized", "This session may not use that repository.")
  rescue StandardError => e
    Rails.logger.error("[GitCredentials] session=#{session&.id} repository=#{params[:repository_id]} failed: #{e.class}")
    render_json_error(:bad_gateway, "unavailable", "The repository credential could not be issued.")
  end

  private

  def unauthorized
    Rails.logger.warn("[GitCredentials] rejected an unauthenticated credential request")
    render_json_error(:unauthorized, "unauthenticated", "The session or its key is not valid.")
  end
end
