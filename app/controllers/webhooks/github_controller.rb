# frozen_string_literal: true

class Webhooks::GithubController < ActionController::API
  # Enforced by Middleware::RequestBodyLimit, ahead of Rails. GitHub caps a delivery
  # at 25 MB and drops a larger one, so this refuses nothing GitHub sends.
  MAX_PAYLOAD_BYTES = 25.megabytes

  before_action :verify_signature

  def receive
    event = request.headers["X-GitHub-Event"]

    case event
    when "check_suite"
      handle_check_suite
    when "workflow_run"
      handle_workflow_run
    when "installation"
      handle_installation
    when "github_app_authorization"
      handle_app_authorization
    when *Trackers::Github::Notifications::TRACKED.keys, *PullRequests::Github::Events::TRACKED.keys
      receive_event(event)
    end

    head :ok
  end

  private

  # A comment on a pull request is both: a tracker comment when the pull request
  # is on a tracked board, and a pull-request comment.
  def receive_event(event)
    payload = request.request_parameters
    if Trackers::Github::Notifications::TRACKED.key?(event)
      Trackers::Github::Webhooks.receive(event, payload, delivery_id: request.headers["X-GitHub-Delivery"])
    end
    PullRequests::Github::Webhooks.receive(event, payload) if PullRequests::Github::Events::TRACKED.key?(event)
  end

  def handle_check_suite
    payload = request.request_parameters
    return unless payload["action"] == "completed"

    suite = payload["check_suite"]
    return unless suite.is_a?(Hash)
    return unless suite["status"] == "completed"

    repo_full_name = payload.dig("repository", "full_name")
    return if repo_full_name.blank?

    conclusion = suite["conclusion"]
    pr_numbers = Array(suite["pull_requests"]).filter_map do |pull_request|
      next unless pull_request.is_a?(Hash)

      Integer(pull_request["number"], exception: false)
    end

    pr_numbers.each do |pr_number|
      ResolveGithubChecksJob.perform_later(
        repo_full_name: repo_full_name,
        pr_number: pr_number,
        conclusion: conclusion
      )
    end
  end

  def handle_workflow_run
    payload = request.request_parameters
    return unless payload["action"] == "completed"

    workflow_run = payload["workflow_run"]
    return unless workflow_run.is_a?(Hash)

    repo_full_name = payload.dig("repository", "full_name")
    return if repo_full_name.blank?

    run_id = Integer(workflow_run["id"], exception: false)
    return unless run_id

    conclusion = workflow_run["conclusion"]

    ResolveGithubWorkflowJob.perform_later(
      repo_full_name: repo_full_name,
      run_id: run_id,
      conclusion: conclusion
    )
  end

  # A person revoked the App's access to their account on GitHub: their stored
  # connection is dead, whoever else shares that GitHub account included.
  def handle_app_authorization
    payload = request.request_parameters
    return unless payload["action"] == "revoked"

    github_id = Integer(payload.dig("sender", "id"), exception: false)
    return unless github_id

    OauthCredential.for_github_user(github_id).find_each do |credential|
      credential.update!(status: :revoked, encrypted_access_token: nil, encrypted_refresh_token: nil)
    end
  end

  def handle_installation
    payload = request.request_parameters
    installation_id = Integer(payload.dig("installation", "id"), exception: false)
    return unless installation_id

    Github::InstallationEvents.apply(action: payload["action"].to_s, installation_id: installation_id,
                                     permissions: payload.dig("installation", "permissions"))
  end

  def verify_signature
    secret = Settings.github.webhook_secret
    return head :unauthorized if secret.blank?

    sig_header = request.headers["X-Hub-Signature-256"]
    return head :unauthorized if sig_header.blank?

    expected = "sha256=#{OpenSSL::HMAC.hexdigest('SHA256', secret, request.raw_post)}"
    head :unauthorized unless ActiveSupport::SecurityUtils.secure_compare(sig_header, expected)
  end
end
