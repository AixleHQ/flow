# frozen_string_literal: true

module AzureDevops
  # Pull requests, their changed files, and their review threads.
  #
  # Azure's review model is threads-of-comments, not a flat comment list: a
  # reply needs the thread id, and an inline thread carries file and iteration
  # coordinates. Flattening that into "comments" is what makes an agent answer
  # the wrong conversation, so the shape is preserved rather than simplified.
  class PullRequestService
    DEFAULT_LIMIT = 50
    MAX_LIMIT = 100

    def initialize(integration)
      @integration = integration
    end

    attr_reader :integration

    def list(repository, state: "active", source_branch: nil, limit: DEFAULT_LIMIT, skip: 0)
      client, resolved = client_for(:"repositories.read", project_id: repository.external_project_id)
      payload = client.get(*repo_path(repository), "pullrequests",
                           family: :git, project: resolved.project_id,
                           params: {
                             "searchCriteria.status" => azure_status(state),
                             "searchCriteria.sourceRefName" => (qualified_ref(source_branch) if source_branch.present?),
                             "$top" => clamp(limit), "$skip" => skip.to_i
                           })

      items = Array(payload["value"]).map { |pr| summarize(pr) }
      { pull_requests: items, has_more: items.size >= clamp(limit),
        next_cursor: items.size >= clamp(limit) ? (skip.to_i + items.size).to_s : nil }.compact
    end

    # The list endpoint truncates `description`. Anything that needs the body —
    # which is most of what an agent reads a PR for — has to come from here.
    def get(repository, pull_request_id)
      client, resolved = client_for(:"repositories.read", project_id: repository.external_project_id)
      pr = client.get(*repo_path(repository), "pullrequests", pull_request_id.to_s,
                      family: :git, project: resolved.project_id,
                      params: { includeCommits: false, includeWorkItemRefs: true })

      verify_pr_scope!(pr, repository, resolved)
      summarize(pr, full: true)
    end

    # Changed files for one iteration. Explicitly metadata: Azure returns paths
    # and change types, not a textual patch, and fabricating a diff from that
    # list is how an agent ends up reviewing code that does not exist.
    def changes(repository, pull_request_id, iteration: nil, limit: DEFAULT_LIMIT, skip: 0)
      client, resolved = client_for(:"repositories.read", project_id: repository.external_project_id)
      iteration_id = iteration.presence || latest_iteration(client, resolved, repository, pull_request_id)
      payload = client.get(*repo_path(repository), "pullrequests", pull_request_id.to_s,
                           "iterations", iteration_id.to_s, "changes",
                           family: :git, project: resolved.project_id,
                           params: { "$top" => clamp(limit), "$skip" => skip.to_i, "$compareTo" => 0 })

      entries = Array(payload["changeEntries"]).map do |entry|
        { path: entry.dig("item", "path"), original_path: entry["originalPath"], change_type: entry["changeType"],
          is_folder: entry.dig("item", "isFolder"), object_id: entry.dig("item", "objectId") }.compact
      end

      {
        iteration: iteration_id,
        changes: entries,
        diff_available: false,
        note: "File metadata only — Azure does not return a textual patch here. " \
              "Fetch file contents or compute a git diff over the iteration's commits for the actual changes.",
        has_more: entries.size >= clamp(limit),
        next_cursor: entries.size >= clamp(limit) ? (skip.to_i + entries.size).to_s : nil
      }.compact
    end

    # Creation is not idempotent upstream, so the operations ledger owns the
    # retry contract. Draft by default: an agent opening a PR that is
    # immediately review-ready and policy-triggering should be a deliberate act.
    def create(repository, source_branch:, target_branch:, title:, description: nil, draft: true)
      client, resolved = client_for(:"pull_requests.write", project_id: repository.external_project_id)
      body = {
        # Azure requires fully qualified refs. A bare branch name is accepted by
        # nothing and produces an unhelpful validation error.
        sourceRefName: qualified_ref(source_branch),
        targetRefName: qualified_ref(target_branch),
        title: title.to_s,
        description: description.to_s,
        isDraft: draft != false
      }

      pr = client.post(*repo_path(repository), "pullrequests", body: body,
                                                               family: :git, project: resolved.project_id)
      summarize(pr, full: true)
    end

    def update(repository, pull_request_id, attributes)
      client, resolved = client_for(:"pull_requests.write", project_id: repository.external_project_id)
      body = {
        title: attributes[:title],
        description: attributes[:description],
        isDraft: attributes[:draft],
        targetRefName: (qualified_ref(attributes[:target_branch]) if attributes[:target_branch].present?),
        status: attributes[:status]
      }.compact
      raise ValidationFailed, "Nothing to update" if body.empty?
      if body[:status] && !%w[active abandoned].include?(body[:status].to_s)
        raise ValidationFailed, "status must be active or abandoned"
      end

      pr = client.patch(*repo_path(repository), "pullrequests", pull_request_id.to_s,
                        body: body, family: :git, project: resolved.project_id)
      summarize(pr, full: true)
    end

    def list_threads(repository, pull_request_id, limit: DEFAULT_LIMIT)
      client, resolved = client_for(:"repositories.read", project_id: repository.external_project_id)
      payload = client.get(*repo_path(repository), "pullrequests", pull_request_id.to_s, "threads",
                           family: :git, project: resolved.project_id)

      threads = Array(payload["value"]).reject { |t| t["isDeleted"] }.map { |t| summarize_thread(t) }
      { threads: threads.first(clamp(limit)), has_more: threads.size > clamp(limit) }
    end

    # The votes cast on a pull request, one per change, oldest first. The update
    # event that announces a vote carries every reviewer's current vote and not
    # whose changed; Azure also writes each vote as a system thread, and that
    # names the voter. The thread properties are undocumented: the voter is a key
    # into the thread's `identities`, or on Azure DevOps Services sometimes only
    # a display name.
    def vote_updates(repository, pull_request_id)
      client, resolved = client_for(:"repositories.read", project_id: repository.external_project_id)
      payload = client.get(*repo_path(repository), "pullrequests", pull_request_id.to_s, "threads",
                           family: :git, project: resolved.project_id)

      Array(payload["value"]).filter_map { |thread| vote_update(thread) }
    end

    # A general thread has no file context; an inline one carries a path plus
    # line coordinates validated against an iteration. Passing line numbers for
    # the wrong iteration silently anchors the comment to unrelated code.
    def create_thread(repository, pull_request_id, content:, file_path: nil, right_line: nil, iteration: nil)
      client, resolved = client_for(:"pull_request_threads.write", project_id: repository.external_project_id)
      body = { comments: [ { parentCommentId: 0, content: content.to_s, commentType: "text" } ], status: "active" }

      if file_path.present?
        iteration_id = iteration.presence || latest_iteration(client, resolved, repository, pull_request_id)
        body[:threadContext] = {
          filePath: file_path.to_s,
          rightFileStart: { line: right_line.to_i, offset: 1 },
          rightFileEnd: { line: right_line.to_i, offset: 1 }
        }
        body[:pullRequestThreadContext] = {
          changeTrackingId: 0,
          iterationContext: { firstComparingIteration: iteration_id.to_i, secondComparingIteration: iteration_id.to_i }
        }
      end

      thread = client.post(*repo_path(repository), "pullrequests", pull_request_id.to_s, "threads",
                           body: body, family: :git, project: resolved.project_id)
      summarize_thread(thread)
    end

    def reply_to_thread(repository, pull_request_id, thread_id, content:)
      client, resolved = client_for(:"pull_request_threads.write", project_id: repository.external_project_id)
      comment = client.post(*repo_path(repository), "pullrequests", pull_request_id.to_s,
                            "threads", thread_id.to_s, "comments",
                            body: { content: content.to_s, commentType: "text" },
                            family: :git, project: resolved.project_id)
      summarize_comment(comment)
    end

    def update_thread_status(repository, pull_request_id, thread_id, status:)
      allowed = %w[active fixed wontFix closed pending byDesign]
      raise ValidationFailed, "status must be one of #{allowed.join(', ')}" unless allowed.include?(status.to_s)

      client, resolved = client_for(:"pull_request_threads.write", project_id: repository.external_project_id)
      thread = client.patch(*repo_path(repository), "pullrequests", pull_request_id.to_s, "threads", thread_id.to_s,
                            body: { status: status.to_s }, family: :git, project: resolved.project_id)
      summarize_thread(thread)
    end

    # ----- Parity extension: reviewers, votes, completion -----

    def reviewers(repository, pull_request_id)
      client, resolved = client_for(:"repositories.read", project_id: repository.external_project_id)
      payload = client.get(*repo_path(repository), "pullrequests", pull_request_id.to_s, "reviewers",
                           family: :git, project: resolved.project_id)

      Array(payload["value"]).map { |reviewer| summarize_reviewer(reviewer) }
    end

    # Azure identifies a reviewer by its identity id, not by a name or an email,
    # and an unknown id is a 400 rather than a no-op. Resolution happens in the
    # tool layer so this stays a thin translation.
    def add_reviewer(repository, pull_request_id, reviewer_id:, required: false)
      client, resolved = client_for(:"pull_requests.write", project_id: repository.external_project_id)
      # An identity that is ALREADY a reviewer keeps its vote. Sending a flat
      # `vote: 0` reset it — adding a reviewer to a pull request that had been
      # approved silently destroyed the approval, and on a branch with an
      # approval policy that un-blocks and re-blocks completion with nothing
      # said. Adding is about membership, not about a verdict.
      existing = reviewers(repository, pull_request_id).find { |r| r[:id].to_s == reviewer_id.to_s }

      reviewer = client.put(*repo_path(repository), "pullrequests", pull_request_id.to_s,
                            "reviewers", reviewer_id.to_s,
                            body: { vote: existing ? existing[:vote].to_i : 0, isRequired: required },
                            family: :git, project: resolved.project_id)
      summarize_reviewer(reviewer)
    end

    # Azure's vote vocabulary is numeric and asymmetric: 10 approve,
    # 5 approve-with-suggestions, 0 no vote, -5 waiting for author,
    # -10 rejected. Named here so a caller never has to post a bare integer.
    VOTES = { "approve" => 10, "approve_with_suggestions" => 5, "reset" => 0,
              "waiting_for_author" => -5, "reject" => -10 }.freeze

    def vote(repository, pull_request_id, reviewer_id:, vote:)
      value = VOTES[vote.to_s]
      raise ValidationFailed, "vote must be one of #{VOTES.keys.join(', ')}" if value.nil?

      client, resolved = client_for(:"pull_requests.write", project_id: repository.external_project_id)
      # PUT, like adding one. The `isFlagged`/`hasDeclined` complaint this used
      # to produce was never about the reviewer being unknown — it was the wrong
      # verb reaching a different handler. It was mapped to "Azure does not
      # recognize reviewer X", which turned an unclear error into a confidently
      # wrong one: the reviewer existed, `list_pull_request_reviewers` returned
      # it, and the same id worked over PUT with the same token.
      reviewer = client.put(*repo_path(repository), "pullrequests", pull_request_id.to_s,
                            "reviewers", reviewer_id.to_s,
                            body: { vote: value },
                            family: :git, project: resolved.project_id)
      summarize_reviewer(reviewer)
    end

    # Completion, with two guards the design insists on.
    #
    # The expected source commit is sent as `lastMergeSourceCommit`, so a push
    # that lands between reading the pull request and completing it makes Azure
    # refuse rather than merge code the caller never saw. And the response is not
    # the answer: Azure accepts the request and completes asynchronously, so a
    # 200 here means "accepted", and the caller re-reads until the status is
    # actually `completed` or reports it as pending.
    #
    # bypassPolicy is never set. A pull request blocked by branch policy stays
    # blocked.
    MERGE_STRATEGIES = %w[noFastForward squash rebase rebaseMerge].freeze

    # Without a `merge_strategy` Azure merges the way the target branch's
    # policy allows, a merge commit by default.
    def complete(repository, pull_request_id, expected_commit:, merge_strategy: nil,
                 delete_source_branch: false, commit_message: nil)
      if merge_strategy.present? && !MERGE_STRATEGIES.include?(merge_strategy.to_s)
        raise ValidationFailed, "merge_strategy must be one of #{MERGE_STRATEGIES.join(', ')}"
      end
      raise ValidationFailed, "expected_commit is required to complete a pull request" if expected_commit.blank?

      client, resolved = client_for(:"pull_requests.complete", project_id: repository.external_project_id)

      # Read before writing. A pull request that is already completed needs no
      # request at all, and answering plain `completed: true` for both cases hid
      # which of them happened — an agent could not tell a merge it performed
      # from a no-op on something merged last week. The ledger reports a replay
      # the same way; this is the provider-state equivalent.
      current = get(repository, pull_request_id)
      return current.merge(completed: true, already_completed: true) if current[:status] == "completed"

      # The guard, enforced HERE rather than trusted to Azure.
      #
      # `lastMergeSourceCommit` is sent below, and the description promised Azure
      # would refuse a completion whose expected commit no longer matched — "what
      # stops this merging code you did not review". Azure does no such thing: a
      # completion with an all-zeros commit id merged the branch anyway. The one
      # documented protection against landing unreviewed code was inert, and the
      # parameter was accepted, echoed and never compared.
      #
      # Compared against the read above, which is the same state the caller was
      # told to take `expected_commit` from.
      actual = current[:last_merge_source_commit]
      if actual.present? && actual != expected_commit.to_s
        raise Conflict.new(
          "Pull request #{pull_request_id} has moved to #{actual} since #{expected_commit} was read. " \
          "Re-read it and review the new commits before completing.",
          details: { current_commit: actual, expected_commit: expected_commit.to_s }
        )
      end

      body = {
        status: "completed",
        lastMergeSourceCommit: { commitId: expected_commit.to_s },
        completionOptions: {
          mergeStrategy: merge_strategy.presence&.to_s,
          deleteSourceBranch: delete_source_branch == true,
          bypassPolicy: false,
          mergeCommitMessage: commit_message.presence
        }.compact
      }

      accepted = client.patch(*repo_path(repository), "pullrequests", pull_request_id.to_s,
                              body: body, family: :git, project: resolved.project_id)
      confirm_completion(repository, pull_request_id, accepted)
    end

    # Re-read until Azure confirms, rather than reporting the acceptance as a
    # merge. A pull request that is still `active` after the last read is
    # reported as pending with its merge status — "we asked, it has not landed
    # yet" — which is the honest answer and the one that does not invite a
    # second completion attempt.
    def confirm_completion(repository, pull_request_id, accepted, attempts: 3, interval: nil)
      interval = interval || AppConfig.completion_poll_interval
      attempts.times do |index|
        current = get(repository, pull_request_id)
        return current.merge(completed: true) if current[:status] == "completed"
        return current.merge(completed: false, abandoned: true) if current[:status] == "abandoned"

        sleep(interval) unless index == attempts - 1
      end

      summarize(accepted, full: true).merge(
        completed: false,
        pending: true,
        note: "Azure accepted the completion but the pull request has not finished merging. " \
              "Re-read it rather than completing again — branch policies or a merge conflict may still block it."
      )
    end

    # Who this connection is to Azure. A vote is cast as an identity, and a
    # connection can only vote as itself.
    def own_identity
      client, = client_for(:"pull_requests.write")
      user = client.get("_apis", "connectionData", family: :location)["authenticatedUser"].to_h
      raise IntegrationUnavailable, "Azure did not say which identity this connection is" if user["id"].blank?

      { id: user["id"], name: user["providerDisplayName"].presence || user["customDisplayName"] }.compact
    end

    # PR ↔ work item is an artifact relation on the WORK ITEM, added through the
    # work item patch API — it is not a field on the pull request. Linking never
    # transitions the work item's state.
    def artifact_id(repository, pull_request_id)
      project_id = repository.external_project_id
      "vstfs:///Git/PullRequestId/#{project_id}%2F#{repository.external_id}%2F#{pull_request_id}"
    end

    private

    def client_for(capability, project_id: nil)
      CredentialProvider.client_for(integration, capability: capability, project_id: project_id)
    end

    def repo_path(repository)
      [ "_apis", "git", "repositories", repository.external_id.to_s ]
    end

    def clamp(limit)
      (limit.presence || DEFAULT_LIMIT).to_i.clamp(1, MAX_LIMIT)
    end

    def azure_status(state)
      case state.to_s
      when "completed" then "completed"
      when "abandoned" then "abandoned"
      when "all" then "all"
      else "active"
      end
    end

    def qualified_ref(branch)
      name = branch.to_s
      name.start_with?("refs/") ? name : "refs/heads/#{name}"
    end

    def latest_iteration(client, resolved, repository, pull_request_id)
      payload = client.get(*repo_path(repository), "pullrequests", pull_request_id.to_s, "iterations",
                           family: :git, project: resolved.project_id)
      Array(payload["value"]).map { |i| i["id"].to_i }.max || 1
    end

    # A pull request id is only unique within a repository, and a caller could
    # name one from elsewhere. Confirm the answer is about the repository and
    # project this connection actually covers.
    def verify_pr_scope!(pr, repository, resolved)
      repo_id = pr.dig("repository", "id")
      project_id = pr.dig("repository", "project", "id")
      return if repo_id == repository.external_id && (project_id.nil? || project_id == resolved.project_id)

      raise NotAuthorized, "That pull request is not in this repository"
    end

    def summarize(pr, full: false)
      base = {
        id: pr["pullRequestId"],
        title: pr["title"],
        status: pr["status"],
        is_draft: pr["isDraft"],
        source_branch: pr["sourceRefName"].to_s.delete_prefix("refs/heads/"),
        target_branch: pr["targetRefName"].to_s.delete_prefix("refs/heads/"),
        author: pr.dig("createdBy", "displayName"),
        created_at: pr["creationDate"],
        merge_status: pr["mergeStatus"],
        last_merge_source_commit: pr.dig("lastMergeSourceCommit", "commitId"),
        url: web_url(pr)
      }
      return base.compact unless full

      base.merge(
        description: pr["description"],
        reviewers: Array(pr["reviewers"]).map { |r| { name: r["displayName"], vote: r["vote"] } },
        work_items: Array(pr["workItemRefs"]).map { |w| w["id"] }
      ).compact
    end

    def summarize_thread(thread)
      context = thread["threadContext"]
      {
        id: thread["id"],
        status: thread["status"],
        file_path: context&.dig("filePath"),
        right_line: context&.dig("rightFileStart", "line"),
        left_line: context&.dig("leftFileStart", "line"),
        published_at: thread["publishedDate"],
        comments: Array(thread["comments"]).reject { |c| c["isDeleted"] }.map { |c| summarize_comment(c) }
      }.compact
    end

    def vote_update(thread)
      return if thread["isDeleted"] || thread_property(thread, "CodeReviewThreadType") != "VoteUpdate"

      vote = thread_property(thread, "CodeReviewVoteResult")
      key = thread_property(thread, "CodeReviewVotedByIdentity").to_s
      identity = thread["identities"].to_h[key].to_h
      voter = { id: identity["id"].presence || (key if key.match?(/\A\h{8}-/)),
                name: identity["displayName"].presence || thread_property(thread, "CodeReviewVotedByDisplayName") }.compact
      return if vote.nil? || voter.empty?

      { thread_id: thread["id"], vote: vote.to_i, voter: voter, published_at: thread["publishedDate"] }
    end

    def thread_property(thread, name)
      value = thread["properties"].to_h[name]
      value.is_a?(Hash) ? value["$value"] : value
    end

    def summarize_reviewer(reviewer)
      {
        id: reviewer["id"],
        name: reviewer["displayName"],
        unique_name: reviewer["uniqueName"],
        vote: reviewer["vote"],
        vote_label: VOTES.key(reviewer["vote"]),
        required: reviewer["isRequired"],
        has_declined: reviewer["hasDeclined"]
      }.compact
    end

    def summarize_comment(comment)
      {
        id: comment["id"],
        parent_id: comment["parentCommentId"],
        author: comment.dig("author", "displayName"),
        content: comment["content"],
        comment_type: comment["commentType"],
        published_at: comment["publishedDate"]
      }.compact
    end

    # Azure does not return a browser link for a pull request: `_links` carries
    # self, repository, branches and commits, and no `web` entry at all. Reading
    # one meant every tool result promised a `url` and shipped nothing.
    #
    # So it is built from the repository's own `webUrl` — provider data, not a
    # guess — and still checked to be https on the configured host, so a tool
    # result can never hand an agent a link somewhere else.
    def web_url(pr)
      base = pr.dig("repository", "webUrl").to_s
      return nil if base.blank?

      uri = begin
        URI.parse(base)
      rescue URI::InvalidURIError
        nil
      end
      return nil unless uri.is_a?(URI::HTTPS)
      return nil unless uri.host == URI.parse(AppConfig.api_host).host

      id = pr["pullRequestId"]
      id.present? ? "#{base.chomp('/')}/pullrequest/#{id}" : nil
    end
  end
end
