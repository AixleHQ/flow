# frozen_string_literal: true

module Github
  class RepositoryService
    # Listings are walked a page (100 rows) at a time up to this many pages: the
    # whole listing for any real account, but never an unbounded walk inside a
    # web request — Octokit's own auto_paginate has no limit.
    MAX_PAGES = 10
    UNANSWERED = [ Octokit::ServerError, Faraday::TimeoutError, Faraday::ConnectionFailed ].freeze

    def initialize(integration)
      @integration = integration
    end

    # What this connection can attach.
    #
    # The two modes ask GitHub different questions, because they are different
    # kinds of credential: an installation covers the repositories an App was
    # granted, a personal access token covers the repositories its owner can
    # reach. `/installation/repositories` answers only the first and refuses a
    # token with 403 "Resource not accessible by personal access token", so PAT
    # mode asks `/user/repos` instead.
    def list_available
      repos = []
      if pat_mode?
        paged(into: repos) { |c| c.repos(nil, affiliation: "owner,collaborator,organization_member", per_page: 100) }
      else
        paged(within: :repositories, into: repos) { |c| c.list_app_installation_repositories(per_page: 100) }
      end
      repos.map { |repo| map_repo(repo) }
    rescue Octokit::Error, *UNANSWERED => e
      Rails.logger.warn("[Github::RepositoryService] Failed to list repos: #{e.class}: #{e.message}")
      return [] unless rate_limited?(e) || UNANSWERED.any? { |klass| e.is_a?(klass) }

      raise ::RepositoryService::ListingFailed.unavailable("GitHub", rate_limited: rate_limited?(e),
                                                                     partial: repos.map { |repo| map_repo(repo) })
    end

    def find_repo(full_name)
      map_repo(client.repository(full_name))
    rescue Octokit::Error, Faraday::TimeoutError, Faraday::ConnectionFailed => e
      Rails.logger.warn("[Github::RepositoryService] Failed to find repo #{full_name}: #{e.message}")
      nil
    end

    # GitHub's reason for refusing this connection the repository's files, which a clone
    # needs; nil when it can read them or GitHub could not be asked. The repository can be
    # listed and still refused: a fine-grained token with only Metadata, or a classic token
    # in an organization that forbids classic tokens.
    def contents_refusal(full_name)
      client.commits(full_name, per_page: 1)
      nil
    rescue Octokit::Conflict
      nil # an empty repository: there is nothing to read yet, and nothing was refused
    rescue Octokit::Error, Faraday::TimeoutError, Faraday::ConnectionFailed => e
      return github_reason(e) if refused?(e)

      Rails.logger.warn("[Github::RepositoryService] Could not check access to #{full_name}: #{e.message}")
      nil
    end

    def list_branches(full_name)
      paged { |c| c.branches(full_name, per_page: 100) }.map(&:name)
    rescue Octokit::Error, Faraday::TimeoutError, Faraday::ConnectionFailed => e
      raise ::RepositoryService::AccessRefused, "GitHub refused access to #{full_name}: #{github_reason(e)}" if refused?(e)

      Rails.logger.warn("[Github::RepositoryService] Failed to list branches for #{full_name}: #{e.message}")
      if rate_limited?(e) || UNANSWERED.any? { |klass| e.is_a?(klass) }
        raise ::RepositoryService::ListingFailed.unavailable("GitHub", rate_limited: rate_limited?(e), listing: "branches")
      end

      []
    end

    def configure(repository)
      # GitHub uses App installation webhooks — no per-repository setup needed.
      # A PAT connection registers no webhook of its own either: a local
      # deployment is usually unreachable from github.com, so a hook would fail
      # to create or silently never deliver. CI gates on a PAT connection
      # resolve through GateReconciler's polling instead of an event.
    end

    def remove(repository)
      # GitHub uses App installation webhooks — no per-repository cleanup needed
    end

    private

    def pat_mode?
      @integration.github_pat?
    end

    # GitHub answers a rate limit with a 403 (TooManyRequests) or a 429, which Octokit
    # leaves a plain ClientError.
    def rate_limited?(error)
      error.is_a?(Octokit::TooManyRequests) || (error.is_a?(Octokit::ClientError) && error.response_status == 429)
    end

    # TooManyRequests is a Forbidden too: a rate limit says nothing about access.
    def refused?(error)
      error.is_a?(Octokit::NotFound) || (error.is_a?(Octokit::Forbidden) && !error.is_a?(Octokit::TooManyRequests))
    end

    # Octokit's message wraps GitHub's sentence in the request line and a docs link.
    def github_reason(error)
      body = JSON.parse(error.response_body.to_s)
      (body.is_a?(Hash) && body["message"].presence) || error.message
    rescue JSON::ParserError
      error.message
    end

    def client
      Octokit::Client.new(access_token: Github::TokenService.new(@integration).generate_installation_token)
    end

    # The first page comes from the block; later ones follow the Link header.
    # `within` names the key that holds the rows when a page wraps them; `into`
    # collects them, so a caller still has the pages read before a failure.
    def paged(within: nil, into: [])
      github = client
      rows = into.concat(rows_of(yield(github), within))
      response = github.last_response
      (MAX_PAGES - 1).times do
        link = response&.rels&.[](:next)
        break unless link

        response = link.get
        rows.concat(rows_of(response.data, within))
      end
      rows
    end

    def rows_of(page, within)
      Array(within ? page[within] : page)
    end

    def map_repo(repo)
      {
        full_name: repo.full_name,
        default_branch: repo.default_branch || "main",
        clone_url: repo.clone_url,
        is_private: repo.private,
        description: repo.description
      }
    end
  end
end
