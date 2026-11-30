# frozen_string_literal: true

require "test_helper"

module PullRequests
  module AzureDevops
    # The Azure adapter of the pull-request port over the canonical
    # FakeAzureDevops services (docs/testing.md §4). The HTTP shapes those fakes
    # return are pinned by test/services/azure_devops/pull_request_service_test.rb.
    class ProviderTest < ActiveSupport::TestCase
      HEAD = PullRequestsProviderContract::CONTRACT_SHA

      setup do
        with_azure_devops_enabled
        @company = create(:company)
        @user = create(:user, :admin, company: @company)
        @integration = create(:integration, :azure_devops, :active, company: @company, connected_by: @user,
                                            enabled_capabilities: ::AzureDevops::IntegrationService::ALL_CAPABILITIES)
        @repository = create(:repository, :azure_devops, integration: @integration, scope: @integration.project,
                                          azure_repository_name: "api")
        @fakes = stub_azure_devops!(integration: @integration)
        @provider = PullRequests::Provider.for(@integration)
      end

      include PullRequestsProviderContract

      def contract_provider = @provider
      def contract_repository = @repository
      def contract_owned_url(number) = "#{@repository.clone_url}/pullrequest/#{number}"

      def arrange_open_pull_request(number:, head_sha:)
        @fakes.pull_requests.stub_pull_request(number, status: "active", last_merge_source_commit: head_sha)
      end

      def arrange_merged_pull_request(number:)
        @fakes.pull_requests.stub_pull_request(number, status: "completed")
      end

      def arrange_merge_accepted(number:) = nil
      def arrange_comment_created(number:, body:) = nil

      def assert_merge_not_attempted(_number)
        assert_empty @fakes.pull_requests.calls_to(:complete)
      end

      def pull_requests = @fakes.pull_requests

      test "the registry hands out this adapter for an Azure DevOps connection" do
        assert_instance_of Provider, @provider
      end

      # == reads ==

      test "reads a pull request as the port's value" do
        pull_requests.stub_pull_request(9, status: "active", is_draft: false, last_merge_source_commit: HEAD,
                                           merge_status: "conflicts", reviewers: [ { name: "Ada", vote: 10 } ])

        pr = @provider.get(@repository, "#{@repository.clone_url}/pullrequest/9?_a=files")

        assert_equal [ 9, "open", false, HEAD, false ], [ pr.number, pr.state, pr.draft, pr.head_sha, pr.mergeable ]
        assert_equal [ "feature/1", "main", [ "Ada" ] ], [ pr.source_branch, pr.target_branch, pr.reviewers ]
        assert_equal 9, @provider.number_of(@repository, "!9")
        error = assert_raises(Error) { @provider.get(@repository, "https://dev.azure.com/other/p/_git/x/pullrequest/9") }
        assert_equal "validation_failed", error.code
      end

      test "lists by Azure's state and the source branch" do
        pull_requests.stub_pull_request(9, status: "completed")

        page = @provider.list(@repository, state: "merged", source_branch: "feature/1", cursor: nil, limit: 20)

        assert_equal [ [ 9, "merged" ] ], page.items.map { |pr| [ pr.number, pr.state ] }
        assert_equal [ "completed", "feature/1" ], pull_requests.calls_to(:list).last.values_at(:state, :source_branch)
        assert_raises(Error) { @provider.list(@repository, state: "draft", source_branch: nil, cursor: nil, limit: 20) }
      end

      test "changed files are repository-relative, without folders, and name a rename's old path" do
        fakes = stub_azure_devops!(integration: @integration, pull_requests: { changes: [
          { path: "/app", change_type: "edit", is_folder: true },
          { path: "/app/new.rb", change_type: "add" },
          { path: "/app/moved.rb", original_path: "/app/old.rb", change_type: "edit, rename" },
          { path: "/app/gone.rb", change_type: "delete" }
        ] })
        provider = PullRequests::Provider.for(@integration)

        files = provider.changes(@repository, 9, cursor: nil, limit: 50).items

        assert_equal [ [ "app/new.rb", nil, "added" ], [ "app/moved.rb", "app/old.rb", "renamed" ],
                       [ "app/gone.rb", nil, "removed" ] ],
                     files.map { |f| [ f.path, f.old_path, f.status ] }
        assert_nil files.first.additions
        assert_nil fakes.pull_requests.last_call[:iteration]
      end

      test "comments are the threads' text comments, addressed as thread/comment" do
        stub_azure_devops!(integration: @integration, pull_requests: { threads: [
          { id: 4, status: "fixed", file_path: "/app/x.rb", right_line: 12,
            comments: [ { id: 1, author: "Ada", content: "why?", published_at: "2026-11-30T10:00:00Z" },
                        { id: 2, parent_id: 1, author: "Aixle", content: "because" } ] },
          { id: 5, comments: [ { id: 1, author: "Azure", content: "Ada voted 10", comment_type: "system" } ] },
          { id: 6, status: "active", comments: [ { id: 1, author: "Bob", content: "general" } ] }
        ] })
        provider = PullRequests::Provider.for(@integration)

        comments = provider.list_comments(@repository, 9, cursor: nil, limit: 2)

        assert_equal [ [ "4/1", nil, "app/x.rb", 12, true ], [ "4/2", "4/1", "app/x.rb", 12, true ] ],
                     comments.items.map { |c| [ c.id, c.parent_id, c.file_path, c.line, c.resolved ] }
        assert_equal "2", comments.next_cursor
        rest = provider.list_comments(@repository, 9, cursor: comments.next_cursor, limit: 2)
        assert_equal [ [ "6/1", false ] ], rest.items.map { |c| [ c.id, c.resolved ] }
        assert_nil rest.next_cursor
      end

      test "checks follow the blocking branch policies" do
        stub_azure_devops!(integration: @integration, builds: { policies: { evaluations: [
          { id: "a", status: "approved", type: "Build", blocking: true, enabled: true },
          { id: "b", status: "rejected", type: "Comment requirements", blocking: false, enabled: true },
          { id: "c", status: "rejected", type: "Work item linking", blocking: true, enabled: false }
        ] } }).pull_requests.stub_pull_request(9, last_merge_source_commit: HEAD)
        provider = PullRequests::Provider.for(@integration)

        checks = provider.checks(@repository, 9)

        assert_equal [ "passed", HEAD ], [ checks.state, checks.head_sha ]
        assert_equal [ [ "Build", "passed", true ], [ "Comment requirements", "failed", false ] ],
                     checks.items.map { |item| item.values_at(:name, :status, :blocking) }
      end

      test "checks are none when the pull request has no policies, and pending while one runs" do
        stub_azure_devops!(integration: @integration, builds: { policies: { evaluations: [] } })
        assert_equal "none", PullRequests::Provider.for(@integration).checks(@repository, 9).state

        stub_azure_devops!(integration: @integration, builds: { policies: { evaluations: [
          { id: "a", status: "running", type: "Build", blocking: true }
        ] } })
        assert_equal "pending", PullRequests::Provider.for(@integration).checks(@repository, 9).state
      end

      # == writes ==

      test "creates a draft pull request" do
        pr = @provider.create(@repository, source_branch: "fix", target_branch: "main", title: "Fix", description: "Why",
                                           draft: true)

        assert_equal [ "fix", "Fix", "Why", true ], [ pr.source_branch, pr.title, pr.description, pr.draft ]
        assert pr.url.start_with?(@repository.clone_url)
      end

      test "closing abandons, reopening reactivates, and a merged pull request takes neither" do
        closed = @provider.update(@repository, 9, state: "closed", target_branch: "release")
        assert_equal [ "closed", "release" ], [ closed.state, closed.target_branch ]
        assert_equal({ target_branch: "release", status: "abandoned" }, pull_requests.calls_to(:update).last[:attributes])

        assert_equal "open", @provider.update(@repository, 9, state: "open").state

        pull_requests.stub_pull_request(9, status: "completed")
        error = assert_raises(Error::Conflict) { @provider.update(@repository, 9, state: "closed") }
        assert_equal({ state: "merged" }, error.details)
      end

      test "a comment starts a thread, inline on a repository path, and a reply lands in the comment's thread" do
        inline = @provider.add_comment(@repository, 9, body: "Here", file_path: "app/x.rb", line: 12, reply_to: nil)
        assert_equal [ "/app/x.rb", 12 ], pull_requests.calls_to(:create_thread).last.values_at(:file_path, :right_line)
        assert_equal "Here", inline.body

        reply = @provider.add_comment(@repository, 9, body: "Done", file_path: nil, line: nil, reply_to: "4/2")
        assert_equal 4, pull_requests.calls_to(:reply_to_thread).last[:thread_id]
        assert_equal [ "4/6", "4/1" ], [ reply.id, reply.parent_id ]

        assert_equal "validation_failed",
                     assert_raises(Error) { @provider.add_comment(@repository, 9, body: "x", reply_to: "thread-4") }.code
        assert_equal "validation_failed",
                     assert_raises(Error) { @provider.add_comment(@repository, 9, body: "x", file_path: "a.rb") }.code
      end

      test "a review is this connection's vote, with its comment in a new thread" do
        review = @provider.review(@repository, 9, verdict: "request_changes", body: "Please add a test")

        vote = pull_requests.calls_to(:vote).last
        assert_equal [ "aixle-identity", "waiting_for_author" ], vote.values_at(:reviewer_id, :vote)
        assert_equal "Please add a test", pull_requests.calls_to(:create_thread).last[:content]
        assert_equal [ "Aixle", "request_changes" ], [ review.reviewer, review.verdict ]

        @provider.review(@repository, 9, verdict: "unapprove")
        assert_equal "reset", pull_requests.calls_to(:vote).last[:vote]
        assert_raises(Error) { @provider.review(@repository, 9, verdict: "reject") }
      end

      test "a merge sends the reviewed commit and Azure's name for the strategy" do
        pull_requests.stub_pull_request(9, status: "active", last_merge_source_commit: HEAD)

        result = @provider.merge(@repository, 9, expected_head_sha: HEAD, strategy: "fast_forward",
                                                 delete_source_branch: true, message: "Ship it")

        assert result.merged
        call = pull_requests.calls_to(:complete).last
        assert_equal [ HEAD, "rebase", true, "Ship it" ],
                     call.values_at(:expected_commit, :merge_strategy, :delete_source_branch, :commit_message)
        assert_raises(Error) do
          @provider.merge(@repository, 9, expected_head_sha: HEAD, strategy: "octopus", delete_source_branch: false,
                                          message: nil)
        end
      end

      test "a merge Azure accepted and has not finished is pending, not merged" do
        fakes = stub_azure_devops!(integration: @integration, pull_requests: { completed: false })
        fakes.pull_requests.stub_pull_request(9, status: "active", last_merge_source_commit: HEAD)

        result = PullRequests::Provider.for(@integration).merge(@repository, 9, expected_head_sha: HEAD, strategy: nil,
                                                                                delete_source_branch: false, message: nil)

        assert_equal [ false, true ], [ result.merged, result.pending ]
        assert_nil fakes.pull_requests.calls_to(:complete).last[:merge_strategy]
      end

      test "a merge on a connection that does not enable completion is refused before anything is sent" do
        @integration.update!(settings: @integration.settings.merge(
          "enabled_capabilities" => ::AzureDevops::IntegrationService::ALL_CAPABILITIES - [ "pull_requests.complete" ]
        ))
        pull_requests.stub_pull_request(9, status: "active", last_merge_source_commit: HEAD)

        error = assert_raises(Error) do
          @provider.merge(@repository, 9, expected_head_sha: HEAD, strategy: nil, delete_source_branch: false, message: nil)
        end

        assert_equal "not_authorized", error.code
        assert_match "pull_requests.complete", error.message
        assert_empty pull_requests.calls_to(:complete)
      end

      test "Azure's errors keep their codes, and an unconfirmed write is an unknown outcome" do
        stub_azure_devops!(integration: @integration,
                           pull_requests: { error: ::AzureDevops::OutcomeUnknown.new("no answer") })
        assert_raises(Error::OutcomeUnknown) do
          PullRequests::Provider.for(@integration).create(@repository, source_branch: "a", target_branch: "main",
                                                                       title: "t", description: nil, draft: true)
        end

        stub_azure_devops!(integration: @integration,
                           pull_requests: { error: ::AzureDevops::RateLimited.new("slow down", retry_after: 30) })
        error = assert_raises(Error) { PullRequests::Provider.for(@integration).get(@repository, 9) }
        assert_equal [ "rate_limited", { retry_after: 30 } ], [ error.code, error.details ]
      end
    end
  end
end
