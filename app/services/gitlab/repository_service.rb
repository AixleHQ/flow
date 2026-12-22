# frozen_string_literal: true

module Gitlab
  class RepositoryService
    # GitLab answers 20 rows a page unless asked for more. Projects and branches
    # are walked 100 a page up to these many — the whole listing for any real
    # account or repository, but never an unbounded walk inside a web request.
    MAX_PROJECTS = 1000
    MAX_BRANCHES = 1000
    # Pipelines resolve CI gates; merge-request and note events start
    # pull-request triggers (docs/design/pull-request-triggers.md §7.2).
    HOOK_EVENTS = { pipeline_events: true, merge_requests_events: true, note_events: true }.freeze
    # An unreachable GitLab raises network errors the gem does not wrap in ::Gitlab::Error.
    UNREACHABLE = [ ::Gitlab::Error::Error, *Gitlab::TokenService::NETWORK_ERRORS ].freeze
    # GitLab throttling or not answering, as against refusing the token or the project. A
    # malformed endpoint or a certificate it fails (URI, HTTParty and SSL errors) will not
    # pass in a minute, so those are not here.
    TRANSIENT = [
      ::Gitlab::Error::TooManyRequests, ::Gitlab::Error::InternalServerError, ::Gitlab::Error::BadGateway,
      ::Gitlab::Error::ServiceUnavailable, ::Gitlab::Error::ConnectionTimedOut, Timeout::Error, SystemCallError, IOError, SocketError
    ].freeze

    def initialize(integration)
      @integration = integration
    end

    def list_available
      client = token_service.client
      projects = client.projects(membership: true, per_page: 100).paginate_with_limit(MAX_PROJECTS)
      projects.map { |proj| map_project(proj) }
    rescue *TRANSIENT => e
      Rails.logger.warn("[Gitlab::RepositoryService] Failed to list repos: #{e.message}")
      raise ::RepositoryService::ListingFailed.unavailable("GitLab", rate_limited: e.is_a?(::Gitlab::Error::TooManyRequests))
    rescue *UNREACHABLE => e
      Rails.logger.warn("[Gitlab::RepositoryService] Failed to list repos: #{e.message}")
      []
    end

    def find_repo(full_name)
      client = token_service.client
      proj = client.project(full_name)
      map_project(proj)
    rescue *UNREACHABLE => e
      Rails.logger.warn("[Gitlab::RepositoryService] Failed to find repo #{full_name}: #{e.message}")
      nil
    end

    def list_branches(full_name)
      client = token_service.client
      client.branches(full_name, per_page: 100).paginate_with_limit(MAX_BRANCHES).map(&:name)
    rescue *TRANSIENT => e
      Rails.logger.warn("[Gitlab::RepositoryService] Failed to list branches for #{full_name}: #{e.message}")
      raise ::RepositoryService::ListingFailed.unavailable("GitLab", rate_limited: e.is_a?(::Gitlab::Error::TooManyRequests),
                                                                     listing: "branches")
    rescue *UNREACHABLE => e
      Rails.logger.warn("[Gitlab::RepositoryService] Failed to list branches for #{full_name}: #{e.message}")
      []
    end

    # Several repository rows can point the same GitLab project at this
    # deployment (two Flow projects, or two companies), each with its own hook
    # and secret. A row therefore keeps the id of the hook it registered and only
    # ever deletes that one.
    def configure(repository)
      client = token_service.client
      delete_hook(client, repository.full_name, repository.gitlab_hook_id) if repository.gitlab_hook_id

      webhook_secret = SecureRandom.hex(32)
      hook = client.add_project_hook(
        repository.full_name,
        Gitlab::AppConfig.webhook_url,
        token: webhook_secret,
        **HOOK_EVENTS
      )
      repository.update!(webhook_secret: webhook_secret, gitlab_hook_id: hook.id)
      webhook_secret
    end

    # A hook registered before pull-request triggers existed carries pipeline
    # events only. GitLab never returns a hook's token, so one lacking the
    # events is registered again rather than edited.
    def ensure_hook_events(repository)
      hook = repository.gitlab_hook_id && find_hook(token_service.client, repository)
      return repository.webhook_secret if hook && HOOK_EVENTS.keys.all? { |event| hook.to_h[event.to_s] == true }

      configure(repository)
    end

    def remove(repository)
      return if repository.webhook_secret.blank?

      client = token_service.client
      hook_ids = repository.gitlab_hook_id ? [ repository.gitlab_hook_id ] : unclaimed_hook_ids(client, repository)
      hook_ids.each { |hook_id| delete_hook(client, repository.full_name, hook_id) }
    rescue *UNREACHABLE => e
      Rails.logger.warn("[Gitlab::RepositoryService] Failed to remove webhook for #{repository.full_name}: #{e.message}")
    end

    private

    def find_hook(client, repository)
      client.project_hook(repository.full_name, repository.gitlab_hook_id)
    rescue ::Gitlab::Error::NotFound
      nil
    end

    def delete_hook(client, full_name, hook_id)
      client.delete_project_hook(full_name, hook_id)
    rescue ::Gitlab::Error::NotFound
      nil
    end

    # A row registered before hook ids were kept cannot tell its hook from
    # another row's: GitLab never returns a hook's token. A hook at our URL is
    # this row's only when no other such row names the same GitLab project and
    # no row with a kept id owns it; otherwise it stays.
    def unclaimed_hook_ids(client, repository)
      others = Repository.joins(:integration)
                         .where(integrations: { provider: "gitlab" }, full_name: repository.full_name)
                         .where.not(id: repository.id)
                         .where.not(webhook_secret: [ nil, "" ])
      return [] if others.where(gitlab_hook_id: nil).exists?

      claimed = others.pluck(:gitlab_hook_id)
      client.project_hooks(repository.full_name)
            .select { |hook| hook.url == Gitlab::AppConfig.webhook_url }
            .map(&:id) - claimed
    end

    def token_service
      @token_service ||= Gitlab::TokenService.new(@integration)
    end

    def map_project(proj)
      {
        full_name: proj.path_with_namespace,
        default_branch: proj.default_branch || "main",
        clone_url: proj.http_url_to_repo,
        is_private: proj.respond_to?(:visibility) ? proj.visibility != "public" : true,
        description: proj.description
      }
    end
  end
end
