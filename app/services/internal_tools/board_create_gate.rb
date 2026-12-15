# frozen_string_literal: true

module InternalTools
  class BoardCreateGate < Base
    tool do
      display_name "Board Create Gate"
      description "Create a Gate on a board task. The auto-workflow for the task's column will not fire until all " \
                  "Gates are resolved. Then the task moves to the column named in on_pass (every Gate passed) or " \
                  "on_fail (one failed or went stale); with no column named, the column's workflow runs again. " \
                  "A Gate is TTL-bounded: if its CI webhook never arrives, a periodic sweep asks the provider " \
                  "about the recorded repository and run/check id and resolves the Gate with the real verdict, or marks it stale with a diagnostic reason once it is unreadable or past its TTL."
      tags :board
      input_schema({
        type: "object",
        required: %w[gate_type],
        properties: {
          run_id: {
            type: "integer",
            description: "(github_workflow_completed) GitHub Actions workflow run ID"
          },
          task_id: {
            type: "integer",
            description: TASK_ID_PARAM
          },
          task_number: {
            type: "integer",
            description: TASK_NUMBER_PARAM
          },
          gate_type: {
            type: "string",
            description: "Gate type. Supported: github_checks_completed, github_workflow_completed, " \
                         "gitlab_pipeline_completed, azure_devops_build_completed, " \
                         "azure_devops_pr_policies_satisfied, bitbucket_pr_statuses_completed",
            enum: %w[github_checks_completed github_workflow_completed gitlab_pipeline_completed
                     azure_devops_build_completed azure_devops_pr_policies_satisfied
                     bitbucket_pr_statuses_completed]
          },
          build_id: {
            type: "integer",
            description: "(azure_devops_build_completed) Azure Pipelines build id"
          },
          pull_request_id: {
            type: "integer",
            description: "(azure_devops_pr_policies_satisfied, bitbucket_pr_statuses_completed) Pull request id"
          },
          repository_id: {
            type: "integer",
            description: "(azure_devops_*, bitbucket_*) Aixle repository id. These repositories are addressed by " \
                         "id, not by name — a name would reach a same-named repository in another project."
          },
          expected_commit: {
            type: "string",
            description: "(azure_devops_*, bitbucket_*) The commit this gate is waiting on. A verdict about a " \
                         "different commit leaves the gate pending, because the branch has moved on."
          },
          pr_number: {
            type: "integer",
            description: "(github_checks_completed) Pull request number"
          },
          pipeline_id: {
            type: "integer",
            description: "(gitlab_pipeline_completed) GitLab pipeline id: `checks.pipeline.id` from " \
                         "pull_request_checks for a merge request's pipeline, CI_PIPELINE_ID inside the pipeline, " \
                         "or the number in a .../-/pipelines/<id> URL. Not the per-project `iid`."
          },
          on_pass: {
            type: "string",
            description: Gates::Route::PARAMS[:on_pass]
          },
          on_fail: {
            type: "string",
            description: Gates::Route::PARAMS[:on_fail]
          },
          repo_full_name: {
            type: "string",
            description: "(github_checks_completed, github_workflow_completed, gitlab_pipeline_completed) " \
                         "The repository as this project lists it: owner/repo on GitHub, the full project path " \
                         "on GitLab (e.g. group/subgroup/app). It must be attached to the task's project."
          }
        }
      })
    end

    SUPPORTED_GATE_TYPES = %w[
      github_checks_completed github_workflow_completed gitlab_pipeline_completed
      azure_devops_build_completed azure_devops_pr_policies_satisfied bitbucket_pr_statuses_completed
    ].freeze

    def execute
      require_workflow_context!
      board = BoardContextResolver.resolve(session)
      return error("No board available in current context") unless board

      task = find_task(board.board_tasks)
      return error(task_not_found) unless task

      gate_type = params[:gate_type]
      return error("Unsupported gate_type: #{gate_type}") unless SUPPORTED_GATE_TYPES.include?(gate_type)

      creator = session_user
      return error("Cannot determine the gate creator") unless creator

      metadata = build_metadata(gate_type, task)
      return metadata if metadata.is_a?(Hash) && metadata.key?(:exit_code)

      route = Gates::Route.columns(board, on_pass: params[:on_pass], on_fail: params[:on_fail])
      metadata = metadata.merge(draft_test: true) if draft_test_run?
      # No TaskService path or activity: no human path creates this kind of gate to match,
      # and Pages::Reviews records its own activity for review gates.
      gate = task.gates.create!(gate_type: gate_type, metadata: metadata, creator: creator, **route)

      success({
        id:          gate.id,
        task_id:     task.id,
        task_number: task.number,
        gate_type:   gate.gate_type,
        status:      gate.status,
        metadata:    gate.metadata,
        on_pass:     gate.on_pass_column&.name,
        on_fail:     gate.on_fail_column&.name,
        # When this Gate stops waiting on CI whatever happens, so a step that parks
        # a task can say how long the wait can last.
        expires_at:  gate.expires_at
      }.to_json)
    rescue Gates::Route::UnknownColumn => e
      error(e.message)
    end

    private

    # Azure gates record the repository GUID, never a display name: `full_name`
    # is a display value two organizations can share and a rename changes, so a
    # name would route one organization's build to another's board.
    def azure_metadata(task, reference_key:, reference:)
      return error("#{reference_key} must be a positive integer") unless reference > 0
      return error("repository_id is required for an Azure DevOps gate") if params[:repository_id].blank?

      project = task.board.project
      repository = Repository.visible_for_project(project).find_by(id: params[:repository_id])
      return error("Repository #{params[:repository_id]} is not linked to this task's project") if repository.nil?
      return error("Repository #{repository.id} is not an Azure DevOps repository") unless repository.azure_devops?

      {
        external_repository_id: repository.external_id,
        reference_key => reference,
        expected_commit: params[:expected_commit].presence
      }.compact
    end

    # Waits on every commit status of the pull request's head, keyed by the
    # repository UUID for the same reason Azure gates are keyed by GUID.
    def bitbucket_metadata(task)
      pull_request_id = params[:pull_request_id].to_i
      return error("pull_request_id must be a positive integer") unless pull_request_id > 0
      return error("repository_id is required for a Bitbucket gate") if params[:repository_id].blank?

      repository = Repository.visible_for_project(task.board.project).find_by(id: params[:repository_id])
      return error("Repository #{params[:repository_id]} is not linked to this task's project") if repository.nil?
      return error("Repository #{repository.id} is not a Bitbucket repository") unless repository.bitbucket?

      # `repo_full_name` is for people (the board's link and labels); routing
      # never reads it.
      {
        external_repository_id: repository.external_id,
        repo_full_name: repository.full_name,
        pull_request_id: pull_request_id,
        expected_commit: params[:expected_commit].presence
      }.compact
    end

    def build_metadata(gate_type, task)
      case gate_type
      when "github_checks_completed"
        repo_full_name = params[:repo_full_name]
        pr_number      = params[:pr_number].to_i

        return error("repo_full_name is required") if repo_full_name.blank?
        return error("pr_number must be a positive integer") unless pr_number > 0

        project = task.board.project
        unless Repository.visible_for_project(project).where(full_name: repo_full_name).exists?
          return error("Repository #{repo_full_name} is not linked to this task's project")
        end

        { repo_full_name: repo_full_name, pr_number: pr_number }

      when "github_workflow_completed"
        repo_full_name = params[:repo_full_name]
        run_id         = params[:run_id].to_i

        return error("repo_full_name is required") if repo_full_name.blank?
        return error("run_id must be a positive integer") unless run_id > 0

        project = task.board.project
        unless Repository.visible_for_project(project).where(full_name: repo_full_name).exists?
          return error("Repository #{repo_full_name} is not linked to this task's project")
        end

        { repo_full_name: repo_full_name, run_id: run_id }

      when "azure_devops_build_completed"
        azure_metadata(task, reference_key: :build_id, reference: params[:build_id].to_i)

      when "azure_devops_pr_policies_satisfied"
        azure_metadata(task, reference_key: :pull_request_id, reference: params[:pull_request_id].to_i)

      when "bitbucket_pr_statuses_completed"
        bitbucket_metadata(task)

      when "gitlab_pipeline_completed"
        repo_full_name = params[:repo_full_name]
        pipeline_id    = params[:pipeline_id].to_i

        return error("repo_full_name is required") if repo_full_name.blank?
        return error("pipeline_id must be a positive integer") unless pipeline_id > 0

        project = task.board.project
        unless Repository.visible_for_project(project).where(full_name: repo_full_name).exists?
          return error("Repository #{repo_full_name} is not linked to this task's project")
        end

        { repo_full_name: repo_full_name, pipeline_id: pipeline_id }
      end
    end
  end

  # Backward compatibility: the tool was historically named "board_create_wait".
  # InternalToolExecutor resolves "board_create_wait".camelize → BoardCreateWait,
  # so keep that constant pointing at the renamed class for any Tool record or
  # workflow instruction that still uses the old name.
  BoardCreateWait = BoardCreateGate
end
