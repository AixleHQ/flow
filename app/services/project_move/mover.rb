# frozen_string_literal: true

module ProjectMove
  # Moves a project into another company of the same deployment. Rows are not
  # copied: their tenant columns change in one transaction, so every id, task
  # number, Temporal schedule id and webhook slug stays what it was.
  #
  # Before the transaction it cancels the project's runs and sessions still at work,
  # live agents included, and copies the company assets the project points at.
  # Inside it, under the project's row lock
  # and the row locks of the project's workflows (lock_workflows!),
  # it reads the preflight again and refuses if anything changed: a run or session
  # created in the meantime waits on that lock (their foreign key to the project
  # takes a share lock on its row), so whatever the second reading finds is all
  # there is.
  class Mover
    # Rows that carry project_id/company_id beside a scope pair, under the composite
    # key fk_<table>_project_company. That key cannot follow the project's company
    # from one value to another in either order, so these rows have both columns
    # cleared, the project moves, and the columns are derived again from the pair.
    # That leans on each <table>_tenant_columns check still admitting a row with
    # neither column (AddTenantColumnsToScopedResources); a stricter check needs
    # these keys made DEFERRABLE instead.
    SCOPED = [ Agent, Asset, ConfigItem, Folder, MCPServer, Repository, SessionConcurrencyLimit, Skill, Tool, Workflow ].freeze
    # Rows that carry both columns with nothing tying them together.
    DENORMALIZED = [ Integration, TerminalSession, TriggerEvent, EntityVersion, WebhookEndpoint, YoutrackPairing ].freeze

    def initialize(project:, target:, owner:, member_policy:, confirm_cancellations:, actor:, request: nil)
      @project = project
      @source = project.company
      @target = target
      @owner = owner
      @member_policy = member_policy.to_s
      @confirm_cancellations = ActiveModel::Type::Boolean.new.cast(confirm_cancellations)
      @actor = actor
      @request = request
    end

    def call
      preflight = Preflight.new(project: @project, target: @target)
      refuse_unless_allowed!(preflight)
      cancelled = preflight.cancellation_report
      cancel_work!(preflight)
      copier = AssetCopier.new(project: @project, assets: preflight.company_assets, source: @source).copy!

      begin
        Project.transaction { move!(cancelled, copier) }
      rescue StandardError
        copier.discard!
        raise
      end
    end

    private

    def refuse_unless_allowed!(preflight)
      refuse!(preflight.blockers.join(" ")) unless preflight.movable?
      refuse!("Unknown member policy #{@member_policy.inspect}.") unless @member_policy.in?(MEMBER_POLICIES)
      unless @owner && preflight.owner_candidates.exists?(id: @owner.id)
        refuse!("The new owner must be an active employee or admin of #{@target.name}.")
      end
      if @project.visibility_private? && @owner.id != @project.owner_id
        refuse!("A private project keeps its owner. Move it with its owner, or make it visible to company admins first.")
      end
      if @member_policy == "block" && preflight.missing_members.any?
        refuse!("#{preflight.missing_members.map(&:email).to_sentence} #{preflight.missing_members.one? ? 'is' : 'are'} " \
                "not a member of #{@target.name}. Choose to add or drop them.")
      end
      return if !preflight.cancellations? || @confirm_cancellations

      refuse!("Confirm that the move cancels #{preflight.runs_to_cancel.size} run(s) and " \
              "#{preflight.sessions_to_cancel.size} session(s).")
    end

    # Lifecycle.cancel ends a live session at once, so the second preflight finds
    # nothing at work; its container is torn down afterwards, in a namespace named
    # after the project (KubernetesRuntime#namespace_for), which the move keeps.
    def cancel_work!(preflight)
      preflight.runs_to_cancel.each { |run| WorkflowService.cancel(run: run, by: @actor) }
      preflight.sessions_at_work.find_each do |session|
        Sessions::Lifecycle.cancel(session, error_message: "The project moved to #{@target.name}.")
      end
    end

    def move!(cancelled, copier)
      @project.lock!
      lock_workflows!
      preflight = Preflight.new(project: @project, target: @target)
      refuse!(preflight.blockers.join(" ")) unless preflight.movable?
      refuse!("A run or session started in #{@project.name} while it was being moved. Try again.") if preflight.cancellations?

      report = preflight.to_h.merge(cancelled)
      report["copied_assets"] = report["copied_assets"].map { |row| row.merge("copy_id" => copier.copies[row["id"]]&.id) }
      previous_owner_id = @project.owner_id

      copier.rewrite_references!
      detach_links!(preflight)
      clear_runner_references!
      drop_guarantee!(preflight.reservation) if preflight.reservation_dropped?
      unshare_pages!
      reparent!(preflight)
      report.merge!(resolve_people!(preflight, previous_owner_id))
      verify_tenant_columns!
      audit!(report)
      report
    end

    # Versions.save! locks the workflow row, not the project, so the project lock
    # alone lets a save commit a snapshot naming a source runner after
    # clear_runner_references! has stripped the versions. Every workflow of the
    # project, archived ones included, is locked in id order before the second
    # preflight reads them and is held until the move commits: a save already
    # under way finishes first, and a later one waits and then sees the moved row.
    def lock_workflows!
      Workflow.for_project(@project).order(:id).lock.pluck(:id)
    end

    # Sharing a page was decided for the people of the source; the target's have to decide again.
    def unshare_pages!
      Page.where(project_id: @project.id, shared_with_company: true).update_all(shared_with_company: false, updated_at: Time.current)
    end

    def detach_links!(preflight)
      Repository.where(id: preflight.detached_repositories.map(&:id)).update_all(integration_id: nil, updated_at: Time.current)
      ProjectTracker.where(id: preflight.detached_trackers.map(&:id))
                    .update_all(status: "detached", primary: false, updated_at: Time.current)
      switch_chat_links!(preflight)
      preflight.integration_links.each { |_, links| links.delete_all }
      Integration.where(id: preflight.deactivated_integrations.map(&:first).map(&:id))
                 .update_all(status: "inactive", updated_at: Time.current)
      preflight.deactivated_integrations.each { |integration, _| integration.release_chat_workspace! }
      # A company-wide channel stays with the old company; a channel bound to the
      # project leaves with it, as does every code asked for to connect one.
      TriggerBinding.release_chat_channels!(TriggerBinding.where(project_id: @project.id))
      ChatChannelConnection.where(project_id: @project.id).delete_all
      ChatConnectCode.where(project_id: @project.id).delete_all
    end

    # A link that would duplicate one the workflow or step already has to the
    # successor goes, since a workflow or step attaches an integration once.
    def switch_chat_links!(preflight)
      preflight.chat_successors.each do |integration_id, successor|
        preflight.integration_links.each do |model, links|
          owner = model == StepResourceLink ? :step_id : :workflow_id
          moving = links.where(integration_id: integration_id)
          moving.where(owner => model.where(integration_id: successor.id).select(owner)).delete_all
          moving.update_all(integration_id: successor.id)
        end
      end
    end

    # Every runner the project's rows name is one of the source company's, and
    # fk_workflows_runner_company and fk_terminal_sessions_runner_company would
    # hold the rows to it, so this runs before reparent!. The workflows, archived
    # ones included, switch to Hosted (Preflight lists them). Past runs and
    # sessions are history, none of it live (Preflight), and keep it without the
    # runner. The workflows' versions drop the runner too, Hosted being the
    # absent key as in Snapshot.dump, so no version names a runner of the source
    # company: a deliberate exception to "history is never rewritten"
    # (docs/design/entity-versioning.md, D3). Otherwise, like the asset rewrite,
    # this writes no workflow version.
    def clear_runner_references!
      now = Time.current
      workflows = Workflow.for_project(@project)
      EntityVersion.where(versionable_type: "Workflow", versionable_id: workflows.select(:id))
                   .where("snapshot -> 'runner_id' IS NOT NULL")
                   .update_all(Arel.sql("snapshot = snapshot - 'runner_id'"))
      drop_step_runners_from_versions!(workflows)
      workflows.where.not(runner_id: nil).update_all(runner_id: nil, updated_at: now)
      # A step that named a runner takes the run's runner, and a step run's frozen runner is history.
      Step.unscoped.where(workflow_id: workflows.select(:id)).where.not(runner_id: nil).update_all(runner_id: nil, updated_at: now)
      StepRun.where(workflow_run_id: WorkflowRun.where(project_id: @project.id).select(:id))
             .where.not(runner_id: nil).update_all(runner_id: nil, updated_at: now)
      WorkflowRun.where(project_id: @project.id).where.not(runner_id: nil).update_all(runner_id: nil, updated_at: now)
      TerminalSession.where(project_id: @project.id).where.not(runner_id: nil).update_all(runner_id: nil, updated_at: now)
    end

    # The steps of the workflows' versions name runners too (the key is absent for a step on
    # the run's runner), so the same strip as the workflow's own key reaches into each step.
    def drop_step_runners_from_versions!(workflows)
      EntityVersion.where(versionable_type: "Workflow", versionable_id: workflows.select(:id))
                   .where("jsonb_typeof(snapshot -> 'steps') = 'array'")
                   .where("EXISTS (SELECT 1 FROM jsonb_array_elements(snapshot -> 'steps') AS step WHERE step -> 'runner_id' IS NOT NULL)")
                   .update_all(Arel.sql(<<~SQL.squish))
                     snapshot = jsonb_set(snapshot, '{steps}',
                       (SELECT COALESCE(jsonb_agg(step - 'runner_id'), '[]'::jsonb)
                          FROM jsonb_array_elements(snapshot -> 'steps') AS step))
                   SQL
    end

    # The target has no room for the guarantee. A maximum takes nothing from a
    # company, so it moves with the project.
    def drop_guarantee!(reservation)
      return reservation.destroy! if reservation.max_sessions.nil?

      reservation.update!(guaranteed_sessions: nil, set_before_split: false)
    end

    def reparent!(preflight)
      SCOPED.each { |model| model.where(project_id: @project.id).update_all(project_id: nil, company_id: nil) }
      @project.update_columns(company_id: @target.id, owner_id: @owner.id, name: preflight.name_after,
                              slug: preflight.slug_after, updated_at: Time.current)
      # Before the repositories: fk_repositories_integration_company holds a
      # repository's integration to the repository's company.
      DENORMALIZED.each { |model| model.where(project_id: @project.id).update_all(company_id: @target.id) }
      SCOPED.each do |model|
        model.where(scope_type: "Project", scope_id: @project.id).update_all(project_id: @project.id, company_id: @target.id)
      end
      @project.reload
    end

    def resolve_people!(preflight, previous_owner_id)
      missing = preflight.missing_members
      added = []
      if @member_policy == "add"
        missing.each do |user|
          next if preflight.inactive_target_memberships.key?(user.id)

          user.company_memberships.create!(company: @target, role: "employee", state: "active", accepted_at: Time.current)
          added << user
        end
      end
      dropped = missing - added

      @project.project_collaborators.where(user_id: [ @owner.id, *dropped.map(&:id) ]).delete_all
      BoardVisit.where(board_id: @project.boards.select(:id), user_id: dropped.map(&:id)).delete_all
      previous_owner = preflight.people.find { |user| user.id == previous_owner_id }
      @project.add_collaborator(previous_owner) if previous_owner && previous_owner != @owner && dropped.exclude?(previous_owner)
      cleared = settle_assignees!(dropped)

      {
        "owner" => { "from" => previous_owner_id, "to" => @owner.id },
        "member_policy" => @member_policy,
        "added_members" => added.map { |user| { "id" => user.id, "email" => user.email } },
        "dropped_members" => dropped.map { |user| { "id" => user.id, "email" => user.email } },
        "cleared_assignments" => cleared,
        "emptied_teams" => preflight.teams_emptied_by(dropped.map(&:id)).map { |team| preflight.team_row(team) }
      }
    end

    # An assignee who stays a member of the project's new company keeps the task and
    # becomes a collaborator if that is what it takes to see it; anyone else's
    # assignment is cleared rather than left pointing at someone without access.
    def settle_assignees!(dropped)
      tasks = @project.board_tasks.where.not(assignee_id: nil)
      cleared = tasks.where(assignee_id: dropped.map(&:id))
      rows = cleared.pluck(:id, :number, :assignee_id).map { |id, number, user_id| { "task_id" => id, "number" => number, "user_id" => user_id } }
      BoardTask.where(id: cleared.select(:id)).update_all(assignee_id: nil, updated_at: Time.current)

      User.where(id: tasks.distinct.pluck(:assignee_id)).find_each do |user|
        @project.add_collaborator(user) unless @project.accessible_by?(user)
      end
      rows
    end

    def verify_tenant_columns!
      stale = (SCOPED + DENORMALIZED).select do |model|
        model.where(project_id: @project.id).where.not(company_id: @target.id).exists?
      end
      raise "#{@project.name} still has #{stale.map(&:table_name).to_sentence} rows in another company" if stale.any?
    end

    def audit!(report)
      [ [ @source, "project_moved_out" ], [ @target, "project_moved_in" ] ].each do |company, action|
        Audit.create!(auditable: company, associated: @project, action: action, user: @actor, audited_changes: report,
                      comment: "#{@actor&.email} moved project #{@project.id} from #{@source.name} to #{@target.name}",
                      remote_address: @request&.remote_ip, request_uuid: @request&.uuid)
      end
    end

    def refuse!(message) = raise(Refused, message)
  end
end
