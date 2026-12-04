# frozen_string_literal: true

module PullRequests
  module AzureDevops
    # Azure Repos pull requests behind the pull-request port, over the connection's
    # AzureDevops::PullRequestService (docs/design/azure-devops-pull-requests-on-port.md).
    #
    # Azure keeps review comments in threads and takes a reply only by thread, so a
    # comment id here is "<thread id>/<comment id>", and `reply_to` finds the thread
    # through it.
    class Provider < PullRequests::Provider
      STATES = { "active" => "open", "completed" => "merged", "abandoned" => "closed" }.freeze
      LIST_STATES = { "open" => "active", "merged" => "completed", "closed" => "abandoned", "all" => "all" }.freeze
      UPDATE_STATES = { "open" => "active", "closed" => "abandoned" }.freeze
      STRATEGIES = { "merge_commit" => "noFastForward", "squash" => "squash", "fast_forward" => "rebase" }.freeze
      VOTES = { "approve" => "approve", "unapprove" => "reset", "request_changes" => "waiting_for_author" }.freeze
      MERGEABLE = { "succeeded" => true, "conflicts" => false, "failure" => false, "rejectedByPolicy" => false }.freeze
      RESOLVED_THREAD_STATUSES = %w[fixed wontFix closed byDesign].freeze
      PASSED_POLICIES = %w[approved notApplicable].freeze
      PENDING_POLICIES = %w[queued running].freeze

      def list(repository, state: "open", source_branch: nil, cursor: nil, limit: 20)
        azure_state = LIST_STATES.fetch(state.presence || "open") do
          raise invalid("state must be one of #{LIST_STATES.keys.join(', ')}")
        end
        page = call do
          service.list(repository, state: azure_state, source_branch: source_branch.presence, limit: limit,
                                   skip: offset(cursor))
        end
        Page.new(items: page[:pull_requests].map { |pr| pull_request(pr) }, next_cursor: page[:next_cursor])
      end

      def get(repository, ref)
        pull_request(fetch(repository, number_of(repository, ref)))
      end

      def changes(repository, ref, cursor: nil, limit: 50)
        page = call { service.changes(repository, number_of(repository, ref), limit: limit, skip: offset(cursor)) }
        items = page[:changes].reject { |entry| entry[:is_folder] }.map { |entry| file_change(entry) }
        Page.new(items: items, next_cursor: page[:next_cursor])
      end

      def create(repository, source_branch:, target_branch:, title:, description: nil, draft: true)
        pr = call do
          service.create(repository, source_branch: source_branch, target_branch: target_branch, title: title,
                                     description: description, draft: draft)
        end
        pull_request(pr)
      end

      def update(repository, ref, title: nil, description: nil, target_branch: nil, draft: nil, state: nil)
        id = number_of(repository, ref)
        status = update_status(repository, id, state)
        attributes = { title: title, description: description, target_branch: target_branch, draft: draft,
                       status: status }.compact
        pull_request(call { service.update(repository, id, attributes) })
      end

      def list_comments(repository, ref, cursor: nil, limit: 50)
        threads = call do
          service.list_threads(repository, number_of(repository, ref), limit: ::AzureDevops::PullRequestService::MAX_LIMIT)
        end
        comments = threads[:threads].flat_map { |thread| thread_comments(thread) }
        start = offset(cursor)
        items = comments.drop(start).first(limit)
        Page.new(items: items, next_cursor: ((start + items.size).to_s if comments.size > start + items.size))
      end

      def add_comment(repository, ref, body:, file_path: nil, line: nil, reply_to: nil)
        id = number_of(repository, ref)
        if reply_to.present?
          thread_id = thread_of(reply_to)
          reply = call { service.reply_to_thread(repository, id, thread_id, content: body) }
          return comment(thread_id, reply)
        end
        raise invalid("line is required with file_path") if file_path.present? && line.blank?

        thread = call do
          service.create_thread(repository, id, content: body, file_path: (azure_path(file_path) if file_path.present?),
                                                right_line: line)
        end
        thread_comments(thread).first
      end

      def review(repository, ref, verdict:, body: nil)
        id = number_of(repository, ref)
        vote = VOTES.fetch(verdict.to_s) { raise invalid("verdict must be approve, unapprove or request_changes") }
        identity = call { service.own_identity }
        call { service.vote(repository, id, reviewer_id: identity[:id], vote: vote) }
        add_comment(repository, id, body: body) if body.present?
        Review.new(reviewer: identity[:name] || integration.name, verdict: verdict.to_s, submitted_at: Time.current)
      end

      def merge(repository, ref, expected_head_sha:, strategy: nil, delete_source_branch: false, message: nil)
        id = number_of(repository, ref)
        current = pull_request(fetch(repository, id))
        return MergeResult.new(merged: true, already_merged: true, pending: false, pull_request: current) if current.merged?
        raise Error::Conflict.new("Pull request #{id} is closed", details: { state: current.state }) unless current.open?

        guard_head!(current, expected_head_sha)
        result = call do
          service.complete(repository, id, expected_commit: expected_head_sha.to_s.strip,
                                            merge_strategy: azure_strategy(strategy),
                                            delete_source_branch: delete_source_branch == true,
                                            commit_message: message.presence)
        end
        MergeResult.new(merged: result[:completed] == true, already_merged: result[:already_completed] == true,
                        pending: result[:pending] == true, pull_request: pull_request(result))
      end

      def checks(repository, ref)
        id = number_of(repository, ref)
        head_sha = fetch(repository, id)[:last_merge_source_commit]
        policies = call { ::AzureDevops::BuildService.new(integration).policy_evaluations(repository, id) }
        items = Array(policies[:evaluations]).reject { |evaluation| evaluation[:enabled] == false }.map do |evaluation|
          { name: evaluation[:type], status: policy_state(evaluation[:status]), url: nil,
            blocking: evaluation[:blocking] == true }
        end
        deciding = items.select { |item| item[:blocking] }.presence || items
        Checks.new(state: overall(deciding), head_sha: head_sha, items: items)
      end

      def owns_reference?(repository, ref)
        prefix = "#{repository.clone_url.to_s.chomp('/')}/pullrequest/".downcase
        ref.to_s.downcase.start_with?(prefix) && ref.to_s[prefix.length..].to_s.match?(%r{\A\d+(?:[/?#].*)?\z})
      end

      def number_of(repository, ref)
        text = ref.to_s.strip
        return text.to_i if text.match?(/\A\d+\z/)
        return text.delete_prefix("!").to_i if text.match?(/\A!\d+\z/)
        return text[%r{/pullrequest/(\d+)}i, 1].to_i if owns_reference?(repository, text)

        raise invalid("#{ref.inspect} is not a pull request of #{repository.display_name}")
      end

      private

      def service
        @service ||= ::AzureDevops::PullRequestService.new(integration)
      end

      def fetch(repository, id)
        call { service.get(repository, id) }
      end

      def pull_request(pr)
        PullRequest.new(
          number: pr[:id], url: pr[:url], title: pr[:title], description: pr[:description],
          state: STATES.fetch(pr[:status].to_s, pr[:status].to_s), draft: pr[:is_draft] == true,
          source_branch: pr[:source_branch], target_branch: pr[:target_branch], head_sha: pr[:last_merge_source_commit],
          author: pr[:author], reviewers: Array(pr[:reviewers]).filter_map { |reviewer| reviewer[:name] },
          mergeable: MERGEABLE[pr[:merge_status].to_s], created_at: time(pr[:created_at]), updated_at: nil
        )
      end

      def update_status(repository, id, state)
        return nil if state.blank?

        status = UPDATE_STATES.fetch(state.to_s) { raise invalid("state must be open or closed") }
        if fetch(repository, id)[:status] == "completed"
          raise Error::Conflict.new("Pull request #{id} is merged and cannot be reopened or closed",
                                    details: { state: "merged" })
        end
        status
      end

      def file_change(entry)
        types = entry[:change_type].to_s.split(",").map(&:strip)
        status = if types.include?("add") then "added"
        elsif types.include?("delete") then "removed"
        elsif types.include?("rename") then "renamed"
        else "modified"
        end
        FileChange.new(path: repository_path(entry[:path]),
                       old_path: (repository_path(entry[:original_path]) if status == "renamed"),
                       status: status, additions: nil, deletions: nil)
      end

      def thread_comments(thread)
        resolved = RESOLVED_THREAD_STATUSES.include?(thread[:status].to_s) if thread[:status].present?
        Array(thread[:comments]).reject { |c| c[:comment_type] == "system" }.map do |c|
          comment(thread[:id], c, file_path: repository_path(thread[:file_path]),
                                  line: thread[:right_line] || thread[:left_line], resolved: resolved)
        end
      end

      def comment(thread_id, azure_comment, file_path: nil, line: nil, resolved: nil)
        parent = azure_comment[:parent_id].to_i
        Comment.new(id: "#{thread_id}/#{azure_comment[:id]}", parent_id: ("#{thread_id}/#{parent}" if parent.positive?),
                    author: azure_comment[:author], body: azure_comment[:content], file_path: file_path, line: line,
                    resolved: resolved, created_at: time(azure_comment[:published_at]))
      end

      def thread_of(reply_to)
        reply_to.to_s.strip[%r{\A(\d+)(?:/\d+)?\z}, 1]&.to_i ||
          raise(invalid("reply_to must be a comment id from pull_request_list_comments, such as 12/1"))
      end

      def guard_head!(pull_request, expected)
        return if pull_request.head_sha.present? && pull_request.head_sha == expected.to_s.strip

        raise Error::Conflict.new("Pull request #{pull_request.number} has moved since it was reviewed",
                                  details: { current_head_sha: pull_request.head_sha, expected_head_sha: expected })
      end

      def azure_strategy(strategy)
        return nil if strategy.blank?

        STRATEGIES.fetch(strategy.to_s) { raise invalid("strategy must be one of #{STRATEGIES.keys.join(', ')}") }
      end

      def policy_state(status)
        return "passed" if PASSED_POLICIES.include?(status.to_s)
        return "pending" if PENDING_POLICIES.include?(status.to_s)

        "failed"
      end

      def overall(items)
        states = items.map { |item| item[:status] }
        return "none" if states.empty?
        return "failed" if states.include?("failed")
        return "pending" if states.include?("pending")

        "passed"
      end

      def repository_path(path) = path&.delete_prefix("/")

      def azure_path(path) = path.to_s.start_with?("/") ? path.to_s : "/#{path}"

      def offset(cursor) = [ cursor.to_s.to_i, 0 ].max

      def time(value) = value.present? ? Time.zone.parse(value.to_s) : nil

      def invalid(message) = Error.new(message, code: "validation_failed")

      def call
        yield
      rescue ::AzureDevops::Conflict => e
        raise Error::Conflict.new(e.message, details: e.details)
      rescue ::AzureDevops::OutcomeUnknown => e
        raise Error::OutcomeUnknown, e.message
      rescue ::AzureDevops::RateLimited => e
        raise Error.new(e.message, code: "rate_limited", details: ({ retry_after: e.retry_after } if e.retry_after))
      rescue ::AzureDevops::Error => e
        raise Error.new(e.message, code: e.code, details: e.details)
      end
    end
  end
end
