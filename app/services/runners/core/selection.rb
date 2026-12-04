# frozen_string_literal: true

module Runners
  module Core
    # Whether a person, or a client of the API, may choose `runner_id` on a workflow, a
    # run or a session, and whether a run or a session may go to the runner it names
    # (docs/design/agent-runtimes/DESIGN.md §3.2, §3.4, §8, §11).
    #
    # The choice (`error`, `refusal`, `workflow_error`): a company without the flag has
    # the field refused, null included: a null pick on a run is a hosted override, and
    # without the flag nothing may move a run off its workflow's runner. The one exception
    # is clearing a workflow's own runner (#workflow_error). A pick names a runner the
    # project can see and that is not deleted; a disabled or revoked one can be picked, and
    # the launch then fails with its name (§3.4).
    #
    #   Runners::Core::Selection.error(params[:runner_id], project: project)  # => nil, or the message
    #
    # The launch check (`resolve!`) runs where a run is dispatched, before a step session
    # is built, and when a standalone session is created, so a runner that changed since it
    # was picked is checked again: the flag for the company, visibility to the project,
    # status, and the type's own answer (`Adapter#launch_refusal`). A record with no runner
    # is hosted and returns nil without reading anything, which keeps the hosted path free
    # of the flag (§12.3). A runner that passes every check is returned; every other outcome
    # is a refusal (Errors::Refused), and nothing falls back to hosted. A `manual` runner
    # with no registered machine, or whose every machine failed its reset, is refused as
    # unreachable (§8); one whose machines are all busy is not: its session waits for a free
    # machine at create_container (Core::Allocation).
    #
    #   Runners::Core::Selection.resolve!(run)  # => nil (hosted), the Runner, or raises Errors::Refused
    module Selection
      NOT_ENABLED = "External runners are not enabled for this company."

      module_function

      def error(runner_id, project:)
        refusal(runner_id, project: project)&.last
      end

      # Like `error`, with why: `[:not_enabled | :not_available, message]`, or nil.
      # `:not_available` is the pick of a runner the project cannot use (another tenant's,
      # or deleted); an API answers it 403 (§12.4 step 13).
      def refusal(runner_id, project:)
        return [ :not_enabled, NOT_ENABLED ] unless Feature.enabled?(:external_runners, company: project.company)
        return if runner_id.blank?

        return if Runner.visible_for_project(project).exists?(id: runner_id)

        [ :not_available, "Runner #{runner_id} is not available to project #{project.name}." ]
      end

      # A workflow's runner is checked only when it changes, so a workflow saved with a
      # runner that went away since (or restored with one) stays editable. Switching a
      # workflow back to hosted is allowed without the flag: it is the way out for a
      # company whose flag was turned off while its workflows still name a runner (§11).
      # Unlike a hosted pick on a run, it moves nothing off the workflow's runner behind
      # the person's back.
      def workflow_error(workflow, runner_id)
        return if runner_id.presence&.to_i == workflow.runner_id
        return if runner_id.blank?

        project = workflow.runner_project
        return "A system workflow runs hosted only." if project.nil?

        error(runner_id, project: project)
      end

      # A step's runner is checked like a workflow's, and for the same reason, only when
      # it changes: a step saved with a runner that went away since stays editable. Clearing
      # it (the step then takes the run's runner) is always allowed.
      def step_error(workflow, current_runner_id, runner_id)
        return if runner_id.blank?
        return if runner_id.to_i == current_runner_id

        project = workflow.runner_project
        return "A system workflow runs hosted only." if project.nil?

        error(runner_id, project: project)
      end

      # `pick_from` names where another runner is picked, for the message: the workflow
      # for a run, the step for a step that names its own runner, the session form for a
      # standalone session.
      #
      # `runner_id:` is the runner to check when it is not the record's own: a step run
      # launches on the one frozen on it (StepRun), which can differ from its run's.
      def resolve!(record, pick_from: "on the workflow", runner_id: record.runner_id)
        return nil if runner_id.nil?

        project = record.project
        unless Feature.enabled?(:external_runners, company: project&.company)
          raise Errors::Refused.new(Reasons::UNAVAILABLE, NOT_ENABLED)
        end

        # Looked up through the tenant boundary, never through `record.runner`: a stale or
        # bypassed id that names another project's or company's runner finds nothing, and
        # the message names only the id the record already holds.
        runner = project && TenantScope.owned(Runner, project: project).find_by(id: runner_id)
        if runner.nil?
          raise Errors::Refused.new(Reasons::FORBIDDEN, "Runner #{runner_id} is not available to project #{project&.name}.")
        end

        Infrastructure::Store::RunnerStatus.check!(runner, pick_from)
        refusal = Adapter.for(runner).launch_refusal(runner, pick_from: pick_from)
        raise Errors::Refused.new(refusal.reason, refusal.message) if refusal

        runner
      end
    end
  end
end
