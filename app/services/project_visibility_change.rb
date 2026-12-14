# frozen_string_literal: true

# What a project's new visibility takes from the people it now shuts out
# (docs/design/project-visibility.md): their places in the project's teams, the
# triggers that ran as them, which now run as the project's owner, and their
# runs and sessions at work in it. Nothing is taken when the project opens up.
class ProjectVisibilityChange
  def initialize(project, actor: nil)
    @project = project
    @actor = actor
  end

  def apply!
    leave_teams
    hand_triggers_to_owner
    cancel_runs
    cancel_sessions
  end

  private

  attr_reader :project, :actor

  def shut_out?(user)
    user && !project.accessible_by?(user)
  end

  def leave_teams
    User.where(id: ProjectTeamMember.joins(:project_team).where(project_teams: { project_id: project.id }).select(:user_id))
        .find_each do |user|
      next unless shut_out?(user)

      ProjectTeams::Management.prune!(user, company_id: project.company_id,
                                            reason: "project \"#{project.name}\" is no longer visible to them")
    end
  end

  # The owner always reaches the project, so the trigger keeps running. Saved
  # without validation: run-as validation would refuse an owner with no agent
  # connected, and a run then fails with that reason rather than starting as
  # someone who may no longer see the project.
  def hand_triggers_to_owner
    TriggerBinding.where(project_id: project.id).where.not(created_by_id: [ nil, project.owner_id ])
                  .includes(:created_by).find_each do |binding|
      next unless shut_out?(binding.created_by)

      before = binding.created_by
      binding.transaction do
        binding.update_columns(created_by_id: project.owner_id, updated_at: Time.current)
        Audit.create!(
          auditable: binding, associated: project, user: actor, username: actor&.email,
          action: WorkflowTriggers::RunAs::AUDIT_ACTION,
          audited_changes: { "created_by_id" => [ before.id, project.owner_id ] },
          comment: "Trigger #{binding.id} runs as #{project.owner.name} instead of #{before.name}: " \
                   "the project is no longer visible to them"
        )
      end
    end
  end

  def cancel_runs
    project.workflow_runs.active.includes(:user).find_each do |run|
      next unless shut_out?(run.user)

      WorkflowService.cancel(run: run, by: actor)
    rescue StandardError => e
      Rails.logger.error("[ProjectVisibilityChange] project=#{project.id} run=#{run.id} not cancelled: #{e.class}: #{e.message}")
    end
  end

  def cancel_sessions
    project.terminal_sessions.where(state: TerminalSession::LIVE_STATES + TerminalSession::WAITING_STATES)
           .includes(:user).find_each do |session|
      next unless shut_out?(session.user)

      Sessions::Lifecycle.cancel(session, error_message: "Stopped: the project is no longer visible to this session's owner")
    rescue StandardError => e
      Rails.logger.error("[ProjectVisibilityChange] project=#{project.id} session=#{session.id} not cancelled: #{e.class}: #{e.message}")
    end
  end
end
