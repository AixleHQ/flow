# frozen_string_literal: true

module Github
  # The GitHub endpoints the Projects tracker uses, over the connection's
  # installation token, answering with plain hashes and failing with
  # Trackers::Error.
  #
  # The board (projects, fields, items, status changes) is GraphQL only. Issue
  # writes go through REST, which takes logins and label names as they are,
  # where GraphQL wants a node id for each.
  class ProjectsApi < Http::VendorClient
    API_HOST = "https://api.github.com"
    # Where Aixle keeps files it put on issues: one ref per file (#store_file).
    FILES_REF = "refs/aixle/attachments"
    OPEN_TIMEOUT = 5
    READ_TIMEOUT = 20
    MAX_PROJECT_PAGES = 5
    PERMISSION_HINT = "The Aixle GitHub App needs the Projects (organization) and Issues (repository) " \
                      "permissions, approved by an organization owner"

    CONTENT = <<~GRAPHQL
      fragment IssueParts on Issue {
        id number title body url state stateReason updatedAt
        repository { nameWithOwner }
        issueType { name }
        assignees(first: 20) { nodes { login } }
        labels(first: 50) { nodes { name } }
      }
      fragment PullParts on PullRequest {
        id number title body url state updatedAt
        repository { nameWithOwner }
        assignees(first: 20) { nodes { login } }
        labels(first: 50) { nodes { name } }
      }
      fragment Placement on ProjectV2Item {
        id
        project { id }
        fieldValueByName(name: $field) { ... on ProjectV2ItemFieldSingleSelectValue { name optionId } }
      }
    GRAPHQL

    WITH_PLACEMENTS = <<~GRAPHQL
      ... on Issue { ...IssueParts projectItems(first: 20, includeArchived: false) { nodes { ...Placement } } }
      ... on PullRequest { ...PullParts projectItems(first: 20, includeArchived: false) { nodes { ...Placement } } }
    GRAPHQL

    def self.for(integration) = new(integration)

    def initialize(integration, retry_delay: 0.3, sleeper: Kernel.method(:sleep))
      super(retry_delay: retry_delay, sleeper: sleeper)
      @integration = integration
    end

    # The organization's projects: [{ id:, number:, title:, url:, closed: }].
    def projects(login)
      all = []
      cursor = nil
      MAX_PROJECT_PAGES.times do
        data = graphql(<<~GRAPHQL, login: login, after: cursor)
          query($login: String!, $after: String) {
            organization(login: $login) {
              projectsV2(first: 100, after: $after, orderBy: { field: TITLE, direction: ASC }) {
                pageInfo { hasNextPage endCursor }
                nodes { id number title url closed }
              }
            }
          }
        GRAPHQL
        page = data.dig("organization", "projectsV2")
        raise Trackers::Error.new("GitHub has no organization #{login}", code: "not_found") unless page

        all.concat(page["nodes"].compact.map { |p| p.slice("id", "number", "title", "url", "closed").symbolize_keys })
        break unless page.dig("pageInfo", "hasNextPage")

        cursor = page.dig("pageInfo", "endCursor")
      end
      all
    end

    # A project and its single-select field `field`: { id:, number:, title:, url:,
    # owner:, field: { id:, name:, options: [{ id:, name: }] } | nil }.
    def project(project_id, field:)
      data = graphql(<<~GRAPHQL, id: project_id, field: field)
        query($id: ID!, $field: String!) {
          node(id: $id) {
            ... on ProjectV2 {
              id number title url
              owner { ... on Organization { login } }
              field(name: $field) { ... on ProjectV2SingleSelectField { id name options { id name } } }
            }
          }
        }
      GRAPHQL
      node = data["node"]
      raise Trackers::Error.new("GitHub has no such project, or this connection cannot see it", code: "not_found") if node.blank?

      field_data = node["field"].presence
      {
        id: node["id"], number: node["number"], title: node["title"], url: node["url"], owner: node.dig("owner", "login"),
        field: field_data && { id: field_data["id"], name: field_data["name"],
                               options: field_data["options"].map { |o| { id: o["id"], name: o["name"] } } }
      }
    end

    # The organization's issue types, when it defines any: [{ id:, name: }].
    def issue_types(login)
      data = graphql(<<~GRAPHQL, login: login)
        query($login: String!) { organization(login: $login) { issueTypes(first: 25) { nodes { id name isEnabled } } } }
      GRAPHQL
      Array(data.dig("organization", "issueTypes", "nodes")).select { |t| t["isEnabled"] != false }
                                                           .map { |t| { id: t["id"], name: t["name"] } }
    end

    # An issue or pull request by node id, with the project items it sits in.
    def content(node_id, field:)
      data = graphql(<<~GRAPHQL, id: node_id, field: field)
        query($id: ID!, $field: String!) { node(id: $id) { #{WITH_PLACEMENTS} } }
        #{CONTENT}
      GRAPHQL
      normalize_content(data["node"])
    end

    def content_by_number(owner:, repo:, number:, field:)
      data = graphql(<<~GRAPHQL, owner: owner, repo: repo, number: number.to_i, field: field)
        query($owner: String!, $repo: String!, $number: Int!, $field: String!) {
          repository(owner: $owner, name: $repo) { issueOrPullRequest(number: $number) { #{WITH_PLACEMENTS} } }
        }
        #{CONTENT}
      GRAPHQL
      normalize_content(data.dig("repository", "issueOrPullRequest"))
    end

    # One page of a project's items, filtered with GitHub's project filter
    # syntax: { items: [content with `item`], next_cursor: }. Draft issues are
    # left out; they are not issues anywhere else.
    def items(project_id, query:, field:, limit:, cursor: nil)
      data = graphql(<<~GRAPHQL, id: project_id, query: query.to_s, field: field, first: limit, after: cursor.presence)
        query($id: ID!, $query: String!, $field: String!, $first: Int!, $after: String) {
          node(id: $id) {
            ... on ProjectV2 {
              items(first: $first, after: $after, query: $query) {
                pageInfo { hasNextPage endCursor }
                nodes {
                  ...Placement
                  content { ... on Issue { ...IssueParts } ... on PullRequest { ...PullParts } }
                }
              }
            }
          }
        }
        #{CONTENT}
      GRAPHQL
      page = data.dig("node", "items")
      raise Trackers::Error.new("GitHub has no such project", code: "not_found") unless page

      items = page["nodes"].compact.filter_map do |node|
        content = normalize_content(node["content"], placements: [ node ])
        content if content
      end
      { items: items, next_cursor: page.dig("pageInfo", "hasNextPage") ? page.dig("pageInfo", "endCursor") : nil }
    end

    def comments(node_id, limit:, cursor: nil)
      data = graphql(<<~GRAPHQL, id: node_id, first: limit, after: cursor.presence)
        query($id: ID!, $first: Int!, $after: String) {
          node(id: $id) {
            ... on Issue { comments(first: $first, after: $after) { ...Comments } }
            ... on PullRequest { comments(first: $first, after: $after) { ...Comments } }
          }
        }
        fragment Comments on IssueCommentConnection {
          pageInfo { hasNextPage endCursor }
          nodes { id body createdAt author { login } }
        }
      GRAPHQL
      page = data.dig("node", "comments") || { "nodes" => [] }
      { comments: page["nodes"].compact.map { |c| comment(c) },
        next_cursor: page.dig("pageInfo", "hasNextPage") ? page.dig("pageInfo", "endCursor") : nil }
    end

    def add_comment(node_id, body)
      data = graphql(<<~GRAPHQL, id: node_id, body: body.to_s, write: true)
        mutation($id: ID!, $body: String!) {
          addComment(input: { subjectId: $id, body: $body }) { commentEdge { node { id body createdAt author { login } } } }
        }
      GRAPHQL
      comment(data.dig("addComment", "commentEdge", "node").to_h)
    end

    def set_status(project_id:, item_id:, field_id:, option_id:)
      graphql(<<~GRAPHQL, project: project_id, item: item_id, field: field_id, option: option_id, write: true)
        mutation($project: ID!, $item: ID!, $field: ID!, $option: String!) {
          updateProjectV2ItemFieldValue(input: {
            projectId: $project, itemId: $item, fieldId: $field, value: { singleSelectOptionId: $option }
          }) { projectV2Item { id } }
        }
      GRAPHQL
      true
    end

    # The item's node id.
    def add_to_project(project_id, content_id)
      data = graphql(<<~GRAPHQL, project: project_id, content: content_id, write: true)
        mutation($project: ID!, $content: ID!) {
          addProjectV2ItemById(input: { projectId: $project, contentId: $content }) { item { id } }
        }
      GRAPHQL
      data.dig("addProjectV2ItemById", "item", "id")
    end

    # { node_id:, key: } of the new issue. `type` is an organization issue type name.
    def create_issue(repository, title:, body: nil, assignees: [], labels: [], type: nil)
      raw = rest(:post, "/repos/#{repository_path(repository)}/issues",
                 { title: title, body: body, assignees: assignees.presence, labels: labels.presence, type: type }.compact)
      { node_id: raw["node_id"], key: "#{repository}##{raw['number']}" }
    end

    # `attributes`: title, body, state, assignees (the full list).
    def update_issue(repository, number, attributes)
      rest(:patch, "/repos/#{repository_path(repository)}/issues/#{number.to_i}", attributes)
    end

    def set_labels(repository, number, labels)
      rest(:put, "/repos/#{repository_path(repository)}/issues/#{number.to_i}/labels", { labels: labels })
    end

    def add_labels(repository, number, labels)
      rest(:post, "/repos/#{repository_path(repository)}/issues/#{number.to_i}/labels", { labels: labels })
    end

    def remove_label(repository, number, label)
      rest(:delete, "/repos/#{repository_path(repository)}/issues/#{number.to_i}/labels/#{ERB::Util.url_encode(label)}")
    rescue Trackers::Error => e
      raise unless e.code == "not_found"
    end

    # Rendered HTML of an issue or pull request and its latest comments: the only
    # place GitHub hands an app a fetchable address for a person's private image
    # — a signed URL valid for minutes. [{ id:, html: }], the body first.
    def rendered(node_id)
      data = graphql(<<~GRAPHQL, id: node_id)
        query($id: ID!) {
          node(id: $id) {
            ... on Issue { id bodyHTML comments(last: 100) { nodes { id bodyHTML } } }
            ... on PullRequest { id bodyHTML comments(last: 100) { nodes { id bodyHTML } } }
          }
        }
      GRAPHQL
      node = data["node"].to_h
      [ { id: node["id"], html: node["bodyHTML"].to_s },
        *Array(node.dig("comments", "nodes")).compact.map { |c| { id: c["id"], html: c["bodyHTML"].to_s } } ]
    end

    # Files Aixle stored for issue `number` (Github::ProjectsApi#store_file):
    # [{ ref:, commit:, name:, blob:, size: }].
    def stored_files(repository, number)
      owner, name = repository.to_s.split("/", 2)
      data = graphql(<<~GRAPHQL, owner: owner, repo: name, prefix: "#{FILES_REF}/#{number.to_i}/")
        query($owner: String!, $repo: String!, $prefix: String!) {
          repository(owner: $owner, name: $repo) {
            refs(refPrefix: $prefix, first: 100) {
              nodes { name target { ... on Commit { oid tree { entries { name oid object { ... on Blob { byteSize } } } } } } }
            }
          }
        }
      GRAPHQL
      Array(data.dig("repository", "refs", "nodes")).filter_map do |ref|
        entry = Array(ref.dig("target", "tree", "entries")).first
        next unless entry

        { ref: ref["name"], commit: ref.dig("target", "oid"), name: entry["name"], blob: entry["oid"],
          size: entry.dig("object", "byteSize") }
      end
    end

    # Stores a Trackers::UploadFile as a parentless commit under
    # refs/aixle/attachments/<number>/<content digest> in the issue's own
    # repository (docs/design/tracker-attachments.md §11.2). One ref per file
    # and never moved: a moved ref would orphan the commit an earlier comment
    # links to. The same bytes give the same ref, so a retry finds its file.
    def store_file(repository, number, file)
      path = repository_path(repository)
      ref = "#{FILES_REF}/#{number.to_i}/#{file.sha256[0, 16]}"
      blob = rest(:post, "/repos/#{path}/git/blobs", { content: Base64.strict_encode64(file.io.read), encoding: "base64" })
      tree = rest(:post, "/repos/#{path}/git/trees", { tree: [ { path: file.filename, mode: "100644", type: "blob", sha: blob["sha"] } ] })
      commit = rest(:post, "/repos/#{path}/git/commits",
                    { message: "Aixle Flow: #{file.filename} for ##{number.to_i}", tree: tree["sha"], parents: [] })
      begin
        rest(:post, "/repos/#{path}/git/refs", { ref: ref, sha: commit["sha"] })
      rescue Trackers::Error => e
        raise unless e.code == "validation_failed" && e.message.match?(/already exists/i)

        existing = stored_files(repository, number).find { |f| f[:ref] == ref }
        return existing if existing
      end
      { ref: ref, commit: commit["sha"], name: file.filename, blob: blob["sha"], size: file.size }
    end

    def download_blob(repository, blob_sha, io:, max_bytes:)
      url = "#{API_HOST}/repos/#{repository_path(repository)}/git/blobs/#{ERB::Util.url_encode(blob_sha)}"
      files.download(url, io: io, max_bytes: max_bytes,
                          headers: { "Authorization" => "Bearer #{token}", "Accept" => "application/vnd.github.raw+json",
                                     "X-GitHub-Api-Version" => "2022-11-28" })
    end

    # A person's image by the signed URL rendered HTML gave, or by its own URL on
    # a public repository: either way, no credential travels.
    def download_signed(url, io:, max_bytes:)
      signed_files.download(url, io: io, max_bytes: max_bytes)
    end

    private

    def files
      @files ||= Trackers::FileTransfer.new(name: "GitHub", hosts: [ URI.parse(API_HOST).host ], open_timeout: OPEN_TIMEOUT)
    end

    def signed_files
      @signed_files ||= Trackers::FileTransfer.new(
        name: "GitHub", hosts: [ "github.com", /\A[a-z0-9-]+\.githubusercontent\.com\z/ ],
        redirect_hosts: [ /\A[a-z0-9-]+\.githubusercontent\.com\z/ ], open_timeout: OPEN_TIMEOUT
      )
    end

    def graphql(query, write: false, **variables)
      body = post_json("/graphql", { query: query, variables: variables.compact }, write: write)
      errors = Array(body["errors"])
      raise graphql_error(errors.first) if errors.any?

      body["data"].to_h
    end

    def rest(method, path, body = nil)
      request(method, path, body, write: method != :get)
    end

    def post_json(path, body, write:)
      request(:post, path, body, write: write)
    end

    def request(method, path, body, write:)
      response = call("#{method.to_s.upcase} #{path}", write: write) do
        connection.run_request(method, path, body&.to_json, headers) { |req| req.options.context = { read: !write } }
      end
      parse(response)
    end

    def vendor = "GitHub"
    def request_id_header = "x-github-request-id"
    def timeout_error(message) = Trackers::Error.new(message, code: "timeout")
    def outcome_unknown(message) = Trackers::Error::OutcomeUnknown.new(message)

    # GitHub answers a spent rate limit with a 403 as often as with a 429.
    def classify(response)
      rate_limited?(response) ? :throttled : super
    end

    # GitHub's limits reset by the hour, and a secondary limit asks for a minute or more.
    def throttle_wait(_retry_after) = nil

    def rate_limited?(response)
      response.status == 429 ||
        (response.status == 403 && (response.headers["x-ratelimit-remaining"] == "0" || response.headers["retry-after"]))
    end

    def headers
      {
        "Accept" => "application/vnd.github+json", "Content-Type" => "application/json",
        "X-GitHub-Api-Version" => "2022-11-28", "Authorization" => "Bearer #{token}"
      }
    end

    def token
      @token ||= Github::TokenService.new(@integration).generate_installation_token
    rescue Github::TokenService::UnavailableError => e
      raise Trackers::Error.new(e.message, code: "timeout")
    rescue Github::TokenService::ConfigurationError, Github::TokenService::AuthenticationError => e
      raise Trackers::Error.new("GitHub refused this connection: #{e.message}", code: "not_authorized")
    end

    def parse(response)
      response.body.present? ? JSON.parse(response.body) : {}
    rescue JSON::ParserError
      raise Trackers::Error.new("GitHub returned a non-JSON body", code: "provider_error")
    end

    # GraphQL answers 200 with an error list; `type` is the stable part.
    def graphql_error(error)
      message = error["message"].to_s.truncate(300)
      code = case error["type"]
      when "NOT_FOUND" then "not_found"
      when "FORBIDDEN", "INSUFFICIENT_SCOPES" then "permission_denied"
      when "RATE_LIMITED" then "rate_limited"
      else "validation_failed"
      end
      message = "#{message}. #{PERMISSION_HINT}" if code == "permission_denied"
      Trackers::Error.new(message, code: code)
    end

    def error_for(response)
      return Trackers::Error.new("GitHub is rate limiting this connection", code: "rate_limited",
                                                                           details: { retry_after: response.headers["retry-after"] }) if rate_limited?(response)

      message = error_message(response)
      case response.status
      when 401 then Trackers::Error.new("GitHub rejected this connection's token", code: "not_authorized")
      when 403 then Trackers::Error.new("#{message}. #{PERMISSION_HINT}", code: "permission_denied")
      when 404 then Trackers::Error.new(message.presence || "GitHub has no such resource", code: "not_found")
      when 410, 422 then Trackers::Error.new(message, code: "validation_failed")
      when 500..599 then Trackers::Error.new("GitHub returned #{response.status}", code: "provider_error")
      else Trackers::Error.new(message, code: "provider_error")
      end
    end

    def error_message(response)
      body = JSON.parse(response.body.to_s)
      details = Array(body["errors"]).filter_map { |e| e.is_a?(Hash) ? (e["message"] || [ e["field"], e["code"] ].compact.join(" ")) : e }
      [ body["message"], *details ].compact_blank.join(": ").truncate(300).presence || "GitHub returned #{response.status}"
    rescue JSON::ParserError
      "GitHub returned #{response.status}"
    end

    def normalize_content(node, placements: nil)
      return if node.blank? || node["id"].blank? || node["repository"].blank?

      repository = node.dig("repository", "nameWithOwner")
      pull = node["id"].to_s.start_with?("PR_")
      {
        id: node["id"], number: node["number"], key: "#{repository}##{node['number']}", url: node["url"],
        title: node["title"], body: node["body"], state: node["state"], state_reason: node["stateReason"],
        type: node.dig("issueType", "name") || (pull ? "Pull request" : "Issue"), pull_request: pull,
        repository: repository, updated_at: node["updatedAt"],
        assignees: Array(node.dig("assignees", "nodes")).filter_map { |a| a["login"] },
        labels: Array(node.dig("labels", "nodes")).filter_map { |l| l["name"] },
        placements: Array(placements || node.dig("projectItems", "nodes")).compact.map do |item|
          { item_id: item["id"], project_id: item.dig("project", "id"), status: item.dig("fieldValueByName", "name"),
            option_id: item.dig("fieldValueByName", "optionId") }
        end
      }
    end

    def comment(raw)
      { id: raw["id"], body: raw["body"], created_at: raw["createdAt"], author: raw.dig("author", "login") }
    end

    def repository_path(repository)
      owner, name = repository.to_s.split("/", 2)
      raise Trackers::Error.new("'#{repository}' is not owner/repo", code: "validation_failed") if owner.blank? || name.blank?

      "#{ERB::Util.url_encode(owner)}/#{ERB::Util.url_encode(name)}"
    end

    def connection
      @connection ||= self.class.connection(url: API_HOST, open_timeout: OPEN_TIMEOUT, timeout: READ_TIMEOUT)
    end
  end
end
