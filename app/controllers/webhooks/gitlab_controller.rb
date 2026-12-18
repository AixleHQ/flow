# frozen_string_literal: true

class Webhooks::GitlabController < ActionController::API
  # Wrapping derives its model from the controller name, so it resolves the gitlab
  # gem's `Gitlab` module, whose `respond_to?` builds a default client and raises
  # MissingCredentials: nothing configures a global endpoint.
  wrap_parameters false

  # Enforced by Middleware::RequestBodyLimit, ahead of Rails: the repository is
  # named in the body, so authentication parses it. The hooks handled here
  # (pipeline, merge request, note) run to tens of kilobytes.
  MAX_PAYLOAD_BYTES = 2.megabytes

  before_action :authenticate_by_repository

  def receive
    event = request.headers["X-Gitlab-Event"]

    case event
    when "Pipeline Hook"
      handle_pipeline
    when *PullRequests::Gitlab::Events::HOOKS
      handle_pull_request_event(event)
    end

    head :ok
  end

  private

  def handle_pull_request_event(event)
    parsed = PullRequests::Gitlab::Events.parse(event, request.request_parameters)
    return unless parsed && @repository.integration&.active? && PullRequests::EventPipeline.awaited([ @repository ]).any?

    PullRequests::ProcessEventJob.perform_later(repository_ids: [ @repository.id ], event: parsed.to_job)
  end

  def handle_pipeline
    payload = request.request_parameters
    status = payload.dig("object_attributes", "status")
    return unless status.in?(Gitlab::PipelineStatusService::TERMINAL_STATUSES)

    ResolveGitlabPipelineJob.perform_later(
      repository_id: @repository.id,
      pipeline_id: payload.dig("object_attributes", "id"),
      status: status
    )
  end

  # Several repositories can name the same GitLab project — two companies, or two
  # projects of one — each with its own hook and secret. The delivery belongs to
  # the one whose secret it carries, and resolves that repository's gates only.
  def authenticate_by_repository
    payload = request.request_parameters
    path_with_namespace = payload.dig("project", "path_with_namespace")
    token_header = request.headers["X-Gitlab-Token"]
    return head :unauthorized if path_with_namespace.blank? || token_header.blank?

    @repository = Repository.where(full_name: path_with_namespace).find { |repository| carries_secret_of?(repository, token_header) }
    head :unauthorized unless @repository
  end

  # A row whose secret no configured key can read matches nothing: the rows
  # beside it belong to other projects and companies, and their deliveries must
  # not fail with it.
  def carries_secret_of?(repository, token)
    secret = repository.webhook_secret
    secret.present? && ActiveSupport::SecurityUtils.secure_compare(token, secret)
  rescue Encryptable::DecryptionError => e
    Rails.logger.error("[Webhooks::Gitlab] #{e.message}")
    false
  end
end
