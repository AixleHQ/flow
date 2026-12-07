# frozen_string_literal: true

class Gate < ApplicationRecord
  extend Enumerize

  # CI gate types, i.e. every gate whose resolving event comes from a CI provider
  # and can therefore be reconciled against that provider's API.
  CI_GATE_TYPES = %w[
    github_checks_completed github_workflow_completed gitlab_pipeline_completed
    azure_devops_build_completed azure_devops_pr_policies_satisfied bitbucket_pr_statuses_completed
  ].freeze

  # Provider conclusions that mean "the checks passed" — GitHub's `success` /
  # `neutral` / `skipped` and GitLab's `success` / `skipped`. Anything else a
  # provider reports for a COMPLETED run is a failure, including `nil`: a
  # completed run without a conclusion is not evidence of success.
  # Azure adds `succeeded` (a build) and `approved` (branch policies), Bitbucket
  # `successful` (every commit status passed): each provider's own vocabulary,
  # not a translation into GitHub's, so a provider that grows a new terminal
  # state cannot be silently read as a pass.
  PASSING_CONCLUSIONS = %w[success neutral skipped succeeded approved successful].freeze

  # Newest-first entries kept in `reconciliation_log`. A gate is reconciled every
  # few minutes for at most its TTL, so this is enough to see the whole story of
  # a gate that went stale without letting the column grow unbounded.
  RECONCILIATION_LOG_LIMIT = 20

  # A review gate waits until a member closes the review or a person clears it
  # (docs/design/interactive-pages.md §6.9): it has no TTL, and the CI reconciler
  # never reads it.
  REVIEW_EXPIRES_IN = 100.years

  belongs_to :board_task
  belongs_to :creator, class_name: "User", optional: true
  # Where the task goes once the gate passes or fails. Left empty, the task stays
  # and its column's workflow runs again (TaskService.settle_gates).
  belongs_to :on_pass_column, class_name: "BoardColumn", optional: true
  belongs_to :on_fail_column, class_name: "BoardColumn", optional: true

  # `stale` is terminal like `resolved`, but explicitly NOT a pass: the provider
  # never reported a conclusion (webhook lost and the run/repo unreadable, or the
  # TTL ran out while the run was still going). It stops blocking the column
  # auto-trigger — a gate nothing can ever resolve would wedge the task forever —
  # and carries `diagnostic_reason` so the board can say why.
  enumerize :gate_type,
            in: %i[github_checks_completed github_workflow_completed gitlab_pipeline_completed
                   azure_devops_build_completed azure_devops_pr_policies_satisfied bitbucket_pr_statuses_completed
                   review],
            predicates: true
  enumerize :status, in: %i[pending resolved stale], default: :pending, predicates: true, scope: true

  validates :gate_type, presence: true
  validates :status, presence: true
  validates :expires_at, presence: true
  validate :routes_stay_on_the_task_board

  before_validation :set_expires_at, on: :create

  scope :pending,  -> { where(status: "pending") }
  scope :resolved, -> { where(status: "resolved") }
  scope :stale,    -> { where(status: "stale") }

  # Everything a person may still act on: pending gates plus the stale ones that
  # need attention. Used by the board payload and the delete endpoint.
  scope :unresolved, -> { where(status: %w[pending stale]) }

  scope :ci, -> { where(gate_type: CI_GATE_TYPES) }

  # Ended, but the task has not acted on the outcome yet: it waits for its other
  # pending gates.
  scope :unsettled, -> { where.not(status: "pending").where(settled_at: nil) }

  # Pending CI gates the reconciliation sweep should probe: old enough that the
  # webhook has had a fair chance to arrive, and not probed within the same
  # window. Ordered oldest-first so a backlog drains in creation order.
  scope :reconcilable, ->(now = Time.current, grace: Gate.reconcile_grace) {
    cutoff = now - grace
    pending
      .ci
      .where(created_at: ..cutoff)
      .where("last_reconciled_at IS NULL OR last_reconciled_at <= ?", cutoff)
      .order(:created_at)
  }

  # Scope gates by the repo_full_name stored in their metadata JSONB.
  # Apply after for_repository to keep the result set narrow.
  scope :for_repo_full_name, ->(repo_full_name) {
    where("metadata->>'repo_full_name' = ?", repo_full_name)
  }

  # Scope gates by PR number only — used after the query is already scoped to
  # the correct project(s) via for_repository.
  scope :for_github_pr_number, ->(pr_number) {
    where(gate_type: "github_checks_completed")
      .where("(metadata->>'pr_number')::int = ?", pr_number.to_i)
  }

  # Scope gates by workflow run ID only — used after the query is already
  # scoped to the correct project(s) via for_repository.
  scope :for_github_workflow_run_id, ->(run_id) {
    where(gate_type: "github_workflow_completed")
      .where("(metadata->>'run_id')::bigint = ?", run_id.to_i)
  }

  # Scope gates by GitLab pipeline ID only — used after the query is already
  # scoped to the correct project(s) via for_repository.
  scope :for_gitlab_pipeline_id, ->(pipeline_id) {
    where(gate_type: "gitlab_pipeline_completed")
      .where("(metadata->>'pipeline_id')::bigint = ?", pipeline_id.to_i)
  }

  # Scope gates by Azure build id.
  scope :for_azure_build_id, ->(build_id) {
    where(gate_type: "azure_devops_build_completed")
      .where("(metadata->>'build_id')::bigint = ?", build_id.to_i)
  }

  # Scope gates by Azure pull request id.
  scope :for_azure_pull_request_id, ->(pull_request_id) {
    where(gate_type: "azure_devops_pr_policies_satisfied")
      .where("(metadata->>'pull_request_id')::bigint = ?", pull_request_id.to_i)
  }

  # Bitbucket gates route on the repository UUID, like Azure's on the GUID: a
  # workspace or repository rename changes `full_name`, never the UUID.
  scope :for_bitbucket_repository, ->(repository_uuid) {
    project_ids = Repository.joins(:integration)
                            .where(external_id: repository_uuid, scope_type: "Project", integrations: { provider: "bitbucket" })
                            .pluck(:scope_id).uniq
    where(gate_type: "bitbucket_pr_statuses_completed")
      .joins(board_task: { board_column: { board: :project } })
      .where(projects: { id: project_ids })
      .where("metadata->>'external_repository_id' = ?", repository_uuid.to_s)
  }

  scope :for_projects, ->(project_ids) {
    joins(board_task: { board_column: { board: :project } }).where(projects: { id: project_ids })
  }

  # Scope gates to tasks whose boards belong to projects connected to the given
  # repository. Handles both project-scoped and company-scoped repositories.
  scope :for_repository, ->(repo_full_name) {
    joins(board_task: { board_column: { board: :project } })
      .where(projects: { id: Repository.project_ids_for(repo_full_name) })
  }

  # The Azure equivalent, and deliberately NOT `for_repository`: that one fans an
  # event out to every project that registered a repository with the same
  # `full_name`, which for Azure is a DISPLAY value that two organizations can
  # share and that a rename changes. Routing is on the repository GUID instead.
  scope :for_azure_repository, ->(external_repository_id) {
    project_ids = Repository.where(external_id: external_repository_id, scope_type: "Project")
                            .pluck(:scope_id).uniq
    joins(board_task: { board_column: { board: :project } })
      .where(projects: { id: project_ids })
      .where("metadata->>'external_repository_id' = ?", external_repository_id.to_s)
  }

  class << self
    # How long a CI gate may stay pending before the sweep gives up on it.
    def ttl
      (Settings.gates&.ttl_hours || 12).to_f.hours
    end

    # How long a gate is left alone before (and between) provider probes. The
    # webhook is the happy path; probing a gate created seconds ago would just
    # race it.
    def reconcile_grace
      (Settings.gates&.reconcile_after_minutes || 10).to_f.minutes
    end

    # Cap on gates probed per sweep, so one cron tick does a bounded number of
    # provider requests. A backlog drains over successive ticks.
    def reconcile_batch_size
      (Settings.gates&.reconcile_batch_size || 100).to_i
    end
  end

  def ci?
    CI_GATE_TYPES.include?(gate_type.to_s)
  end

  def age_seconds(now = Time.current)
    (now - created_at).round
  end

  def expired?(now = Time.current)
    expires_at.present? && expires_at <= now
  end

  # What this gate says about CI, collapsing status + recorded conclusion into the
  # four states the board distinguishes: still waiting, passed, failed, or never
  # determined. `pending` here means exactly "no provider verdict yet".
  def ci_status
    return "stale" if stale?
    return "pending" unless resolved?

    passed? ? "succeeded" : "failed"
  end

  # The provider's verdict, whatever key it arrived under: GitHub reports a
  # `conclusion`, GitLab a pipeline `status`.
  def conclusion
    resolution_data["conclusion"].presence || resolution_data["status"].presence
  end

  def passed?
    resolved? && PASSING_CONCLUSIONS.include?(conclusion.to_s)
  end

  # A review closed from the page's chat without a verdict neither passed nor failed:
  # it sends the task nowhere.
  def outcome_column
    return on_pass_column if passed?

    on_fail_column unless review? && conclusion.blank?
  end

  # Where this gate came from, for the board and for agents reading the task:
  # which provider, which repository, and which run/check/pipeline it is waiting
  # on. Everything here is metadata recorded at creation time — the same
  # identifiers the reconciliation sweep probes with.
  def source
    {
      provider: provider,
      repo_full_name: metadata["repo_full_name"],
      reference_type: reference_type,
      reference: reference
    }
  end

  def provider
    case gate_type.to_s
    when "github_checks_completed", "github_workflow_completed" then "github"
    when "gitlab_pipeline_completed" then "gitlab"
    when "azure_devops_build_completed", "azure_devops_pr_policies_satisfied" then "azure_devops"
    when "bitbucket_pr_statuses_completed" then "bitbucket"
    end
  end

  def reference_type
    case gate_type.to_s
    when "github_checks_completed"           then "pr_number"
    when "github_workflow_completed"         then "run_id"
    when "gitlab_pipeline_completed"         then "pipeline_id"
    when "azure_devops_build_completed"      then "build_id"
    when "azure_devops_pr_policies_satisfied" then "pull_request_id"
    when "bitbucket_pr_statuses_completed"    then "pull_request_id"
    end
  end

  # Azure and Bitbucket gates route on the repository's provider id rather than
  # on a display name.
  def azure_repository_id
    metadata["external_repository_id"].presence
  end

  alias external_repository_id azure_repository_id

  def routes_by_external_id? = provider.in?(%w[azure_devops bitbucket])

  # How this gate's repository is named to a person. GitHub and GitLab gates
  # store `repo_full_name`; Azure gates store only the repository GUID, because
  # a display name there is mutable and a gate that routed on one would break
  # when somebody renamed a repo. Reading `repo_full_name` directly is how the
  # stale-gate diagnostic came out as "pull request 813 on  cannot be read" —
  # an operator message naming no repository at all.
  def repository_label
    metadata["repo_full_name"].presence ||
      (azure_repository_id && Repository.find_by(external_id: azure_repository_id)&.display_name) ||
      azure_repository_id
  end

  # The commit the gate was created for. A build or a policy evaluation that
  # answers about a different commit is not evidence about this gate: the branch
  # moved on, and the verdict belongs to code nobody is waiting for.
  def expected_commit
    metadata["expected_commit"].presence
  end

  def reference
    metadata[reference_type]
  end

  # Append one reconciliation outcome to the audit trail and stamp the probe.
  # Called for EVERY probe, including the ones that changed nothing, so a gate
  # that ends up stale carries the evidence for why.
  def record_reconciliation!(outcome:, detail: nil, now: Time.current)
    entry = { "at" => now.utc.iso8601, "outcome" => outcome.to_s }
    entry["detail"] = detail.to_s.truncate(300) if detail.present?

    update!(
      last_reconciled_at: now,
      reconcile_attempts: reconcile_attempts + 1,
      reconciliation_log: ([ entry ] + Array(reconciliation_log)).first(RECONCILIATION_LOG_LIMIT)
    )
  end

  private

  def routes_stay_on_the_task_board
    board_id = board_task&.board_column&.board_id
    { on_pass_column: on_pass_column, on_fail_column: on_fail_column }.each do |attr, column|
      errors.add(attr, "must be a column of the task's board") if column && column.board_id != board_id
    end
  end

  def set_expires_at
    self.expires_at ||= (created_at || Time.current) + (review? ? REVIEW_EXPIRES_IN : self.class.ttl)
  end
end
