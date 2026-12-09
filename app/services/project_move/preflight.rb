# frozen_string_literal: true

module ProjectMove
  # What moving `project` into `target` would do, without doing any of it: what
  # refuses the move, what the move cancels, detaches, copies or renames, and who
  # loses access. The admin reads it before confirming; the Mover reads it again
  # under the project lock and acts on that second reading.
  class Preflight
    attr_reader :project, :source, :target

    def initialize(project:, target:)
      @project = project
      @source = project.company
      @target = target
    end

    def blockers
      list = []
      list << "The project already belongs to #{target.name}." if target.id == source.id
      list << "#{target.name} is #{target.state} and cannot take projects." unless target.active?
      list.concat(runner_blockers)
      list
    end

    def movable? = blockers.empty?

    # People who work on the project now: its owner, collaborators and assignees.
    def people
      @people ||= User.where(id: [ project.owner_id, *project.project_collaborators.pluck(:user_id), *assignee_ids ].uniq)
                      .order(:name).to_a
    end

    def missing_members
      @missing_members ||= begin
        member_ids = target.company_memberships.active.pluck(:user_id).to_set
        people.reject { |user| member_ids.include?(user.id) }
      end
    end

    # A missing member whose membership in the target exists but is not active was
    # suspended, revoked or never accepted there; adding them would overrule that.
    def inactive_target_memberships
      @inactive_target_memberships ||=
        target.company_memberships.where(user_id: missing_members.map(&:id)).not_active
              .pluck(:user_id, :state).to_h
    end

    # How many of the project's tasks each person is assigned: { user_id => count }.
    def assignment_counts
      @assignment_counts ||= project_tasks.where.not(assignee_id: nil).group(:assignee_id).count
    end

    # The project's teams each person is in: { user_id => [team, ...] }.
    def teams_by_member
      @teams_by_member ||= ProjectTeamMember.where(project_team_id: ProjectTeam.where(project_id: project.id).select(:id))
                                            .includes(:project_team).order(:project_team_id)
                                            .group_by(&:user_id).transform_values { |rows| rows.map(&:project_team) }
    end

    # The teams that keep no member once `user_ids` are off the project: a trigger
    # that runs as one, or a task assigned to one, finds nobody to run as.
    def teams_emptied_by(user_ids)
      leaving = user_ids.to_set
      ProjectTeam.where(project_id: project.id).includes(:memberships).order(:name).select do |team|
        team.memberships.any? && team.memberships.all? { |member| leaving.include?(member.user_id) }
      end
    end

    def team_row(team)
      { "id" => team.id, "name" => team.name, "triggers" => team.trigger_bindings.where(enabled: true).count,
        "tasks" => team.assigned_tasks.count }
    end

    def owner_candidates
      target.ownership_candidates.order(:name)
    end

    def runs_to_cancel
      @runs_to_cancel ||= project.workflow_runs.active.includes(:workflow).order(:id).to_a
    end

    # The sessions at work that no run above accounts for: someone's interactive
    # session, live or still in the queue.
    def sessions_to_cancel
      @sessions_to_cancel ||= sessions_at_work.includes(:user).order(:id)
                                              .where.not(id: StepRun.where(workflow_run_id: runs_to_cancel.map(&:id))
                                                                    .select(:terminal_session_id)).to_a
    end

    # Every session that has not ended, a live agent included: the move cancels them all.
    def sessions_at_work
      project.terminal_sessions.where(state: TerminalSession::LIVE_STATES + TerminalSession::WAITING_STATES)
    end

    def cancellations? = runs_to_cancel.any? || sessions_to_cancel.any?

    # A runner belongs to its company, and fk_runners_project_company holds a
    # project's own runner to it (docs/design/agent-runtimes/DESIGN.md §2, §3.4).
    # It cannot follow the project, so it blocks the move, a deleted runner
    # included: its row stays, for the history that names it.
    def own_runners
      @own_runners ||= Runner.where(project_id: project.id).order(:name).to_a
    end

    # The workflows that name a runner, archived ones included: the move rewrites
    # their company too. The runner stays with the source, so the move switches
    # them to Hosted (Mover#clear_runner_references!) rather than refuse.
    def workflows_on_runners
      @workflows_on_runners ||= Workflow.for_project(project).where.not(runner_id: nil)
                                        .includes(:runner, :scope).order(:name).to_a
    end

    # The runs and sessions that name a runner. They are history (the move cancels
    # every run and session still at work first), so the move clears their
    # runner_id rather than refuse.
    def runner_history
      {
        "runs" => project.workflow_runs.where.not(runner_id: nil).count,
        "sessions" => project.terminal_sessions.where.not(runner_id: nil).count
      }
    end

    # Repositories cloned through an integration that stays with the source.
    def detached_repositories
      @detached_repositories ||= Repository.where(scope_type: "Project", scope_id: project.id)
                                           .where.not(integration_id: nil)
                                           .where.not(integration_id: project.integrations.select(:id))
                                           .order(:full_name).to_a
    end

    # Trackers on an integration that stays with the source. Trackers::EventPipeline
    # routes by integration alone, so an attached one would keep feeding the source
    # company's tracker into the moved project. Providers only accept a project's
    # own integration today; this is the guard for a row that predates that rule.
    def detached_trackers
      @detached_trackers ||= project.project_trackers.attached
                                    .where.not(integration_id: project.integrations.select(:id))
                                    .order(:name).to_a
    end

    # Company-wide integrations the project's workflows and steps attach. They stay with the
    # source company, so the move drops those attachments; the project's own integrations
    # move with it and stay attached.
    def detached_integrations
      @detached_integrations ||= Integration.where(id: integration_links.flat_map { |_, links| links.pluck(:integration_id) }.uniq)
                                            .order(:name).to_a
    end

    # The target's company-wide install of the same Slack or Teams workspace, for
    # each detached chat integration it has one for: { integration_id => install }.
    # The move points those attachments at it instead of dropping them.
    def chat_successors
      @chat_successors ||= detached_integrations.filter_map do |integration|
        next unless (integration.slack? || integration.teams?) && integration.chat_workspace_id

        successor = Integration.active.company_wide.where(company_id: target.id, provider: integration.provider,
                                                          chat_workspace_id: integration.chat_workspace_id)
                               .order(:id).first
        [ integration.id, successor ] if successor
      end.to_h
    end

    # The workflows and steps each detached integration is attached to:
    # { integration_id => ["Workflow", "Workflow › Step", ...] }.
    def integration_places
      @integration_places ||= begin
        workflow_links, step_links = integration_links.map(&:last)
        workflows = Workflow.where(id: workflow_ids).pluck(:id, :name).to_h
        steps = Step.unscoped.where(id: step_links.select(:step_id)).pluck(:id, :workflow_id, :name)
                    .to_h { |id, workflow_id, name| [ id, "#{workflows[workflow_id]} › #{name}" ] }
        places = workflow_links.pluck(:integration_id, :workflow_id).map { |id, workflow_id| [ id, workflows[workflow_id] ] } +
                 step_links.pluck(:integration_id, :step_id).map { |id, step_id| [ id, steps[step_id] ] }
        places.group_by(&:first).transform_values { |rows| rows.map(&:last).sort }
      end
    end

    # The attachments the move deletes: [[link class, relation], ...].
    def integration_links
      @integration_links ||= begin
        company_wide = Integration.where(company_id: source.id, project_id: nil).select(:id)
        step_ids = Step.unscoped.where(workflow_id: workflow_ids).select(:id)
        [ [ WorkflowResourceLink, WorkflowResourceLink.where(workflow_id: workflow_ids, integration_id: company_wide) ],
          [ StepResourceLink, StepResourceLink.where(step_id: step_ids, integration_id: company_wide) ] ]
      end
    end

    # The project's own integrations that move but cannot stay connected, with why.
    def deactivated_integrations
      @deactivated_integrations ||= project.integrations.active.order(:id).filter_map do |integration|
        reason = deactivation_reason(integration)
        [ integration, reason ] if reason
      end
    end

    def chat_bindings
      @chat_bindings ||= TriggerBinding.where(project: project, event_type: Chat::EVENT_TYPES).order(:id).to_a
    end

    # Company assets the project's workflows point at. The target cannot see them,
    # so the project takes a copy of each.
    def company_assets
      @company_assets ||= Asset.where(id: referenced_asset_ids, scope_type: "Company", scope_id: source.id,
                                      deleted_at: nil).order(:folder, :name).to_a
    end

    def name_after = free_value(:name) { |n| "#{project.name} (#{n})" }
    def slug_after = free_value(:slug) { |n| "#{project.slug}-#{n}" }

    def reservation = project.session_concurrency_limit

    def dropped_reservation = { "guaranteed_sessions" => reservation.guaranteed_sessions, "max_sessions" => reservation.max_sessions }

    def reservation_dropped?
      return false if reservation.nil?

      !SessionConcurrencyAllocation.new(company_id: target.id, excluding: reservation.id)
        .fits?(reservation.guaranteed_sessions)
    end

    # People who will have no agent credential in the target, so cannot run an agent
    # there until they sign in again.
    def people_without_agent_credentials
      with_credentials = AgentCredential.usable_in(target.id).where(user_id: people.map(&:id)).distinct.pluck(:user_id)
      people.reject { |user| with_credentials.include?(user.id) }
    end

    def to_h
      {
        "source_company" => company_row(source),
        "target_company" => company_row(target),
        "name" => { "from" => project.name, "to" => name_after },
        "slug" => { "from" => project.slug, "to" => slug_after },
        "missing_members" => missing_members.map { |user| user_row(user) },
        **cancellation_report,
        "detached_repositories" => detached_repositories.map { |repo| { "id" => repo.id, "full_name" => repo.full_name } },
        "detached_trackers" => detached_trackers.map { |tracker| { "id" => tracker.id, "name" => tracker.name } },
        "detached_integrations" => detached_integrations.map { |integration| detached_integration_row(integration) },
        "deactivated_integrations" => deactivated_integrations.map do |integration, reason|
          { "id" => integration.id, "name" => integration.name, "provider" => integration.provider.to_s, "reason" => reason }
        end,
        "chat_triggers" => chat_bindings.map { |binding| { "id" => binding.id, "name" => binding.name } },
        "copied_assets" => company_assets.map { |asset| { "id" => asset.id, "path" => asset_path(asset) } },
        "dropped_reservation" => (dropped_reservation if reservation_dropped?),
        "workflows_switched_to_hosted" => workflows_on_runners.map do |workflow|
          { "id" => workflow.id, "name" => workflow.name, "archived" => workflow.archived?, "runner" => runner_name(workflow) }
        end,
        "cleared_runner_references" => runner_history,
        "without_agent_credentials" => people_without_agent_credentials.map { |user| user_row(user) }
      }
    end

    def cancellation_report
      {
        "cancelled_runs" => runs_to_cancel.map { |run| { "id" => run.id, "workflow" => run.workflow&.name, "state" => run.state } },
        "cancelled_sessions" => sessions_to_cancel.map do |session|
          { "id" => session.id, "state" => session.state, "type" => session.session_type, "user" => session.user&.name }
        end
      }
    end

    private

    def runner_blockers
      return [] if own_runners.none?

      [ "#{own_runners.map { |runner| runner_label(runner) }.to_sentence} belong#{'s' if own_runners.one?} " \
        "to this project, and a runner cannot move to another company." ]
    end

    # Through the tenant rule (RunnerReference#owned_runner): a stale id naming
    # another project's runner shows as its id.
    def runner_name(workflow) = workflow.owned_runner&.name || "##{workflow.runner_id}"

    def runner_label(runner) = runner.deleted? ? "Runner #{runner.name} (deleted)" : "Runner #{runner.name}"

    def assignee_ids = assignment_counts.keys

    def project_tasks = BoardTask.joins(:board).where(boards: { project_id: project.id })

    def detached_integration_row(integration)
      row = { "id" => integration.id, "name" => integration.name, "provider" => integration.provider.to_s,
              "attached_to" => integration_places.fetch(integration.id, []) }
      successor = chat_successors[integration.id]
      successor ? row.merge("switched_to" => { "id" => successor.id, "name" => successor.name }) : row
    end

    def deactivation_reason(integration)
      if integration.slack? || integration.teams?
        "Its workspace was connected for #{source.name}; connect it again in #{target.name}."
      elsif integration.azure_devops_installation_id.present?
        "Its Azure DevOps installation, and the tenant consent behind it, belong to #{source.name}."
      elsif github_installation_held_elsewhere?(integration)
        "Its GitHub installation is also connected to #{source.name}, and one installation serves one company: " \
          "#{target.name} cannot connect it again while #{source.name} keeps it."
      end
    end

    def github_installation_held_elsewhere?(integration)
      return false unless integration.provider.to_s == "github" && integration.github_installation_id.present?
      return false if Github::InstallationOwnership.enforced?

      Integration.where(provider: "github", github_installation_id: integration.github_installation_id, status: "active")
                 .where.not(id: integration.id).where.not(company_id: target.id).exists?
    end

    def referenced_asset_ids
      steps = Step.unscoped.where(workflow_id: workflow_ids)
      ids = StepResourceLink.where(step_id: steps.select(:id)).where.not(asset_id: nil).pluck(:asset_id)
      ids += WorkflowResourceLink.where(workflow_id: workflow_ids).where.not(asset_id: nil).pluck(:asset_id)
      ids += steps.pluck(:instructions).flat_map { |text| InstructionReferences.ids(text, "asset") }
      ids += SubStep.where(step_id: steps.select(:id)).pluck(:instructions).flat_map { |text| InstructionReferences.ids(text, "asset") }
      ids.uniq
    end

    def workflow_ids
      @workflow_ids ||= Workflow.where(scope_type: "Project", scope_id: project.id).pluck(:id)
    end

    def free_value(attribute)
      taken = target.projects.where.not(id: project.id).pluck(attribute).to_set
      value = project.public_send(attribute)
      suffix = 1
      value = yield(suffix += 1) while taken.include?(value)
      value
    end

    def company_row(company) = { "id" => company.id, "name" => company.name }
    def user_row(user) = { "id" => user.id, "name" => user.name, "email" => user.email }

    def asset_path(asset) = [ asset.folder.presence, asset.name ].compact.join("/")
  end
end
