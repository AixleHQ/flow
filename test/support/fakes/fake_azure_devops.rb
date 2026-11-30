# frozen_string_literal: true

# In-memory fakes for the app-owned Azure DevOps adapters (testing doctrine R3:
# "one canonical fake per boundary", docs/testing.md). Caller tests — tool
# handlers, controllers, jobs — stub the real constants and get these back
# instead of scattering WebMock stubs through feature tests:
#
#   fakes = stub_azure_devops!(integration: @integration)
#   ...
#   assert fakes.pull_requests.called?(:create)
#
# The canned return shapes are the exact shapes the WebMock contract tests in
# test/services/azure_devops/*_test.rb pin the real adapters to (R4). If a real
# parsed shape drifts, those contract tests fail — keep these in lockstep.
#
# What these deliberately do NOT fake: AzureDevops::CredentialProvider and
# AzureDevops::Client. The authorization chain is the thing most of these tests
# are about, so it stays real; only the HTTP-shaped services above it are
# replaced.
module FakeAzureDevops
  # Shared call recording plus the REAL authorization step.
  #
  # `authorize!` runs AzureDevops::CredentialProvider exactly as the real
  # adapters do, which is what keeps the chain these tests are about live: the
  # deployment switch, the connection's status, the company-owned installation,
  # the approved project scope and the capability profile all still decide. Only
  # the HTTP call underneath is replaced. `resolve!` itself makes no request —
  # a token is fetched lazily when a header is built — so this costs nothing.
  module Recorder
    attr_reader :calls

    def record(method, **args)
      @calls ||= []
      @calls << { method: method }.merge(args)
    end

    def authorize!(capability, project_id: nil)
      return if @integration.nil?

      AzureDevops::CredentialProvider.resolve!(@integration, capability: capability, project_id: project_id)
    end

    def called?(method)
      Array(@calls).any? { |c| c[:method] == method }
    end

    def calls_to(method)
      Array(@calls).select { |c| c[:method] == method }
    end

    def last_call
      Array(@calls).last
    end
  end

  # Mirrors AzureDevops::RepositoryService.
  class RepositoryService
    include Recorder

    DEFAULT_REPO = {
      external_id: "11111111-1111-1111-1111-111111111111",
      external_project_id: "22222222-2222-2222-2222-222222222222",
      external_organization_id: "contoso",
      name: "api",
      project_name: "Customer Platform",
      full_name: "azure_devops:contoso/Customer Platform/api",
      default_branch: "main",
      clone_url: "https://dev.azure.com/contoso/Customer%20Platform/_git/api",
      is_private: true,
      description: nil
    }.freeze

    def initialize(integration = nil, repositories: [ DEFAULT_REPO ], branches: %w[main develop], error: nil)
      @integration = integration
      @repositories = repositories
      @branches = branches
      @error = error
      @calls = []
    end

    def list_available
      authorize!(:"repositories.read")
      record(:list_available)
      # The real adapter swallows its own errors and answers [] so the picker
      # still renders; the fake matches that rather than raising.
      @error ? [] : @repositories
    end

    def find_repo(identifier, project_id: nil)
      authorize!(:"repositories.read")
      record(:find_repo, identifier: identifier)
      raise @error if @error

      @repositories.find { |r| r[:external_id] == identifier.to_s }
    end

    def list_branches(identifier, project_id: nil)
      authorize!(:"repositories.read")
      record(:list_branches, identifier: identifier)
      @error ? [] : @branches
    end

    def configure(repository) = record(:configure, repository: repository)
    def remove(repository) = record(:remove, repository: repository)

    def build_repository(external_id:, scope:, source_branch: nil, purpose: nil)
      authorize!(:"repositories.read")
      record(:build_repository, external_id: external_id, scope: scope, source_branch: source_branch)
      raise @error if @error

      details = @repositories.find { |r| r[:external_id] == external_id.to_s }
      raise AzureDevops::NotFound, "no such repository" if details.nil?

      Repository.new(
        scope: scope, integration: @integration, full_name: details[:full_name],
        clone_url: details[:clone_url], source_branch: source_branch.presence || details[:default_branch],
        is_private: details[:is_private], purpose: purpose,
        external_id: details[:external_id], external_project_id: details[:external_project_id],
        external_organization_id: details[:external_organization_id]
      )
    end
  end

  # Mirrors AzureDevops::PullRequestService.
  class PullRequestService
    include Recorder

    DEFAULT_PR = {
      id: 9, title: "Fix the thing", status: "active", is_draft: true,
      source_branch: "feature/1", target_branch: "main", author: "Aixle",
      merge_status: "succeeded", last_merge_source_commit: "abc123",
      description: "body", reviewers: [], work_items: []
    }.freeze

    DEFAULT_CHANGES = [ { path: "/app/x.rb", change_type: "edit" } ].freeze
    DEFAULT_THREADS = [ { id: 1, status: "active", comments: [ { id: 1, author: "Ada", content: "why?" } ] } ].freeze

    def initialize(integration = nil, pull_request: DEFAULT_PR, error: nil, completed: true,
                   changes: DEFAULT_CHANGES, threads: DEFAULT_THREADS)
      @integration = integration
      @pull_request = pull_request
      @error = error
      @completed = completed
      @changes = changes
      @threads = threads
      @calls = []
    end

    def list(repository, state: "active", source_branch: nil, limit: 50, skip: 0)
      authorize!(:"repositories.read")
      record(:list, repository: repository, state: state, source_branch: source_branch, limit: limit, skip: skip)
      raise @error if @error

      listed = (state == "all" || @pull_request[:status] == state) &&
               (source_branch.nil? || @pull_request[:source_branch] == source_branch)
      { pull_requests: listed ? [ answer(repository) ] : [], has_more: false }
    end

    def get(repository, pull_request_id)
      authorize!(:"repositories.read")
      record(:get, repository: repository, pull_request_id: pull_request_id)
      raise @error if @error

      answer(repository)
    end

    # Override what a read answers, for callers that branch on provider state —
    # completion skips its write when the pull request has already landed.
    def stub_pull_request(id, **attrs)
      @pull_request = @pull_request.merge(id: id.to_i, **attrs)
    end

    def own_identity
      authorize!(:"pull_requests.write")
      record(:own_identity)
      raise @error if @error

      { id: "aixle-identity", name: "Aixle" }
    end

    def changes(repository, pull_request_id, iteration: nil, limit: 50, skip: 0)
      authorize!(:"repositories.read")
      record(:changes, repository: repository, pull_request_id: pull_request_id, iteration: iteration)
      raise @error if @error

      { iteration: iteration || 2, changes: @changes,
        diff_available: false, note: "File metadata only — Azure does not return a textual patch here." }
    end

    def create(repository, source_branch:, target_branch:, title:, description: nil, draft: true)
      authorize!(:"pull_requests.write")
      record(:create, repository: repository, source_branch: source_branch, target_branch: target_branch,
                      title: title, description: description, draft: draft)
      raise @error if @error

      answer(repository).merge(source_branch: source_branch, target_branch: target_branch,
                               title: title, is_draft: draft, description: description)
    end

    def update(repository, pull_request_id, attributes)
      authorize!(:"pull_requests.write")
      record(:update, repository: repository, pull_request_id: pull_request_id, attributes: attributes)
      raise @error if @error

      @pull_request = @pull_request.merge(
        { title: attributes[:title], description: attributes[:description], is_draft: attributes[:draft],
          target_branch: attributes[:target_branch], status: attributes[:status] }.compact
      )
      answer(repository)
    end

    def list_threads(repository, pull_request_id, limit: 50)
      authorize!(:"repositories.read")
      record(:list_threads, repository: repository, pull_request_id: pull_request_id)
      raise @error if @error

      { threads: @threads, has_more: false }
    end

    def create_thread(repository, pull_request_id, content:, file_path: nil, right_line: nil, iteration: nil)
      authorize!(:"pull_request_threads.write")
      record(:create_thread, repository: repository, pull_request_id: pull_request_id, content: content,
                             file_path: file_path, right_line: right_line, iteration: iteration)
      raise @error if @error

      { id: 2, status: "active", file_path: file_path, right_line: right_line,
        comments: [ { id: 5, content: content } ] }
    end

    def reply_to_thread(repository, pull_request_id, thread_id, content:)
      authorize!(:"pull_request_threads.write")
      record(:reply_to_thread, repository: repository, pull_request_id: pull_request_id,
                               thread_id: thread_id, content: content)
      raise @error if @error

      { id: 6, parent_id: 1, content: content }
    end

    def update_thread_status(repository, pull_request_id, thread_id, status:)
      authorize!(:"pull_request_threads.write")
      record(:update_thread_status, repository: repository, pull_request_id: pull_request_id,
                                    thread_id: thread_id, status: status)
      raise @error if @error

      { id: thread_id, status: status }
    end

    def reviewers(repository, pull_request_id)
      authorize!(:"repositories.read")
      record(:reviewers, repository: repository, pull_request_id: pull_request_id)
      raise @error if @error

      [ { id: "rev-1", name: "Ada", vote: 0, vote_label: "reset", required: true } ]
    end

    def add_reviewer(repository, pull_request_id, reviewer_id:, required: false)
      authorize!(:"pull_requests.write")
      record(:add_reviewer, repository: repository, pull_request_id: pull_request_id,
                            reviewer_id: reviewer_id, required: required)
      raise @error if @error

      { id: reviewer_id, vote: 0, vote_label: "reset", required: required }
    end

    def vote(repository, pull_request_id, reviewer_id:, vote:)
      value = AzureDevops::PullRequestService::VOTES[vote.to_s]
      raise AzureDevops::ValidationFailed, "vote must be one of …" if value.nil?

      authorize!(:"pull_requests.write")
      record(:vote, repository: repository, pull_request_id: pull_request_id,
                    reviewer_id: reviewer_id, vote: vote)
      raise @error if @error

      { id: reviewer_id, vote: value, vote_label: vote.to_s }
    end

    # The real adapter refuses an unknown strategy and a blank commit before it
    # sends anything, and reports acceptance rather than a merge until a re-read
    # confirms. Both behaviours are reproduced, because callers branch on them.
    def complete(repository, pull_request_id, expected_commit:, merge_strategy: nil,
                 delete_source_branch: false, commit_message: nil)
      if merge_strategy.present? && !AzureDevops::PullRequestService::MERGE_STRATEGIES.include?(merge_strategy.to_s)
        raise AzureDevops::ValidationFailed, "merge_strategy must be one of …"
      end
      if expected_commit.blank?
        raise AzureDevops::ValidationFailed, "expected_commit is required to complete a pull request"
      end

      authorize!(:"pull_requests.complete")

      # Mirrors the real adapter: a pull request that has already landed is
      # answered from the read, and no completion is sent. Recorded AFTER this
      # so `calls_to(:complete)` stays the honest question "did we try to
      # merge", which is what the guard tests assert on.
      if @pull_request[:status] == "completed"
        return answer(repository).merge(completed: true, already_completed: true)
      end

      # Mirrors the real adapter's guard. Azure does not enforce the expected
      # commit, so the adapter does — a fake that merged regardless would let
      # the protection rot without a test noticing.
      actual = @pull_request[:last_merge_source_commit]
      if actual.present? && actual != expected_commit.to_s
        raise AzureDevops::Conflict.new(
          "Pull request #{pull_request_id} has moved to #{actual} since #{expected_commit} was read.",
          details: { current_commit: actual, expected_commit: expected_commit.to_s }
        )
      end

      record(:complete, repository: repository, pull_request_id: pull_request_id,
                        expected_commit: expected_commit, merge_strategy: merge_strategy,
                        delete_source_branch: delete_source_branch, commit_message: commit_message)
      raise @error if @error

      if @completed
        answer(repository).merge(status: "completed", completed: true)
      else
        answer(repository).merge(completed: false, pending: true,
                                 note: "Azure accepted the completion but the pull request has not finished merging.")
      end
    end

    def artifact_id(repository, pull_request_id)
      "vstfs:///Git/PullRequestId/#{repository.external_project_id}%2F#{repository.external_id}%2F#{pull_request_id}"
    end

    private

    # The real adapter builds `url` from the repository's web address, which is
    # what its clone URL is on Azure.
    def answer(repository)
      @pull_request.reverse_merge(url: "#{repository.clone_url}/pullrequest/#{@pull_request[:id]}")
    end
  end

  # Mirrors AzureDevops::WorkItemService.
  class WorkItemService
    include Recorder

    DEFAULT_ITEM = {
      id: 11, rev: 3, type: "Bug", title: "It breaks", state: "Active",
      assigned_to: "Ada", area_path: "Customer Platform"
    }.freeze

    def initialize(integration = nil, work_item: DEFAULT_ITEM, error: nil)
      @integration = integration
      @work_item = work_item
      @error = error
      @calls = []
      @before_answering = {}
    end

    # The next call to `method` runs `block` once Azure has applied it and
    # before it answers: a Service Hook delivery that reaches Aixle while the
    # request is in flight.
    def before_answering(method, &block)
      @before_answering[method] = block
    end

    def work_item_types(project_id: nil)
      authorize!(:"work_items.read", project_id: project_id)
      record(:work_item_types, project_id: project_id)
      raise @error if @error

      [ { name: "Bug", reference_name: "Microsoft.VSTS.WorkItemTypes.Bug",
          states: [ { name: "Active", category: "InProgress" }, { name: "Resolved", category: "Resolved" } ],
          required_fields: [ "System.Title" ] } ]
    end

    COLUMNS = [
      { name: "New", category: "todo", board: "Stories" },
      { name: "Ready for AI", category: "todo", board: "Stories" },
      { name: "Active", category: "in_progress", board: "Stories" },
      { name: "Closed", category: "done", board: "Stories" }
    ].freeze

    def board_columns(project_id: nil)
      authorize!(:"work_items.read", project_id: project_id)
      record(:board_columns, project_id: project_id)
      raise @error if @error

      COLUMNS
    end

    def query(filters: {}, limit: 50, cursor: nil, project_id: nil)
      authorize!(:"work_items.read", project_id: project_id)
      record(:query, filters: filters, limit: limit, cursor: cursor, project_id: project_id)
      raise @error if @error

      { work_items: [ @work_item ], total_matched: 1, has_more: false }
    end

    def get(work_item_id, project_id: nil)
      authorize!(:"work_items.read", project_id: project_id)
      record(:get, work_item_id: work_item_id, project_id: project_id)
      raise @error if @error

      @work_item
    end

    def comments(work_item_id, limit: 50, cursor: nil, project_id: nil)
      authorize!(:"work_items.read", project_id: project_id)
      record(:comments, work_item_id: work_item_id, limit: limit, cursor: cursor, project_id: project_id)
      raise @error if @error

      { comments: [ { id: 1, author: "Ada", text: "looking" } ], has_more: false }
    end

    def add_comment(work_item_id, text:, project_id: nil)
      authorize!(:"work_items.write", project_id: project_id)
      record(:add_comment, work_item_id: work_item_id, text: text, project_id: project_id)
      raise @error if @error

      answer(:add_comment) { { id: 2, created_at: Time.current.iso8601 } }
    end

    def create(type:, fields: {}, project_id: nil)
      raise AzureDevops::ValidationFailed, "At least System.Title is required" if fields.blank?

      authorize!(:"work_items.write", project_id: project_id)
      record(:create, type: type, fields: fields, project_id: project_id)
      raise @error if @error

      answer(:create) { @work_item.merge(type: type, title: fields[:title]) }
    end

    def update(work_item_id, fields: {}, expected_revision: nil, project_id: nil)
      authorize!(:"work_items.write", project_id: project_id)
      record(:update, work_item_id: work_item_id, fields: fields, expected_revision: expected_revision,
                     project_id: project_id)
      raise @error if @error

      answer(:update) { @work_item.merge(fields).merge(rev: @work_item[:rev] + 1) }
    end

    attr_reader :uploads

    # A file on the work item: attached, or an image embedded in its HTML.
    def add_file(name:, bytes:, origin: :attached, location: nil)
      @files ||= []
      @file_bytes ||= {}
      guid = SecureRandom.uuid
      @file_bytes[guid] = bytes.b
      @files << { id: guid, name: name, size: origin == :attached ? bytes.bytesize : nil, created_at: nil, origin: origin,
                  location: location, url: "https://dev.azure.com/contoso/p/_apis/wit/attachments/#{guid}?fileName=#{name}" }
      guid
    end

    def attachments(work_item_id, project_id: nil)
      authorize!(:"work_items.read", project_id: project_id)
      record(:attachments, work_item_id: work_item_id, project_id: project_id)
      raise @error if @error

      Array(@files).map(&:dup)
    end

    def download_attachment(guid, io:, max_bytes:, project_id: nil)
      authorize!(:"work_items.read", project_id: project_id)
      record(:download_attachment, guid: guid, project_id: project_id)
      bytes = @file_bytes.fetch(guid)
      raise Trackers::Error.new("The file is larger than allowed", code: "too_large") if bytes.bytesize > max_bytes

      io.write(bytes)
      { content_type: "application/octet-stream", size: bytes.bytesize }
    end

    # `fail_link` makes the link call fail once, after the upload landed.
    attr_accessor :fail_link

    def upload_attachment(work_item_id, file, project_id: nil, uploaded: nil)
      authorize!(:"work_items.write", project_id: project_id)
      record(:upload_attachment, work_item_id: work_item_id, name: file.filename, reused_upload: uploaded.present?)
      @uploads ||= []
      unless uploaded
        @uploads << { name: file.filename, bytes: file.io.read }
        uploaded = { "id" => SecureRandom.uuid, "url" => "https://dev.azure.com/contoso/p/_apis/wit/attachments/#{SecureRandom.uuid}" }
      end
      yield uploaded if block_given?
      if fail_link
        self.fail_link = false
        raise AzureDevops::ValidationFailed, "VS402625: the link could not be saved"
      end

      guid = uploaded["url"].split("/").last
      @files ||= []
      @files << { id: guid, name: file.filename, size: file.size, origin: :attached, location: nil, url: uploaded["url"] }
      { id: guid, name: file.filename, size: file.size, url: uploaded["url"] }
    end

    def link_pull_request(work_item_id, artifact_id:, expected_revision: nil, comment: nil, project_id: nil)
      authorize!(:"work_items.write", project_id: project_id)
      record(:link_pull_request, work_item_id: work_item_id, artifact_id: artifact_id,
                                 expected_revision: expected_revision, comment: comment)
      raise @error if @error

      @work_item.merge(relations: [ { rel: "ArtifactLink", url: artifact_id } ])
    end

    private

    def answer(method)
      result = yield
      @before_answering.delete(method)&.call
      result
    end
  end

  # Mirrors AzureDevops::BuildService.
  class BuildService
    include Recorder

    DEFAULT_BUILD = {
      id: 4242, build_number: "20260912.1", repository_id: RepositoryService::DEFAULT_REPO[:external_id],
      status: "completed", result: "succeeded", definition: "CI",
      branch: "main", commit: "abc123"
    }.freeze

    def initialize(integration = nil, build: DEFAULT_BUILD, policies: nil, error: nil)
      @integration = integration
      @build = build
      @policies = policies
      @error = error
      @calls = []
    end

    def list(repository: nil, branch: nil, limit: 25, project_id: nil)
      authorize!(:"builds.read")
      record(:list, repository: repository, branch: branch, limit: limit)
      raise @error if @error

      [ @build ]
    end

    def get(build_id, project_id: nil)
      authorize!(:"builds.read")
      record(:get, build_id: build_id)
      raise @error if @error

      @build.merge(id: build_id.to_i)
    end

    def policy_evaluations(repository, pull_request_id)
      authorize!(:"builds.read")
      record(:policy_evaluations, repository: repository, pull_request_id: pull_request_id)
      raise @error if @error

      @policies || {
        repository_id: repository&.id, pull_request_id: pull_request_id.to_i,
        evaluations: [ { id: "e1", status: "approved", type: "Build", blocking: true, enabled: true } ],
        all_blocking_satisfied: true, blocking_count: 1, unsatisfied: []
      }
    end
  end
end
