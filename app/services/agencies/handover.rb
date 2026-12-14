# frozen_string_literal: true

module Agencies
  # What stops starting the day an agency's people leave a client
  # (docs/design/agency-partners.md §6.6): triggers that still run as one of
  # them, and the client's own people who could take them over but have no agent
  # connected. Display only; handing over is the consultant's job.
  class Handover
    def initialize(company, agency_ids: nil)
      @company = company
      @agency_ids = agency_ids
    end

    def to_h
      { triggers: triggers, people_without_agent: people_without_agent }
    end

    def triggers
      people = agency_rows.pluck(:user_id)
      return [] if people.empty?

      TriggerBinding.active.where(created_by_id: people, run_as_team_id: nil)
                    .where(project_id: @company.projects.with_state(:active).without_visibility(*Project::HIDING_VISIBILITIES).select(:id))
                    .includes(:project, :workflow, :created_by).order(:project_id, :id).map do |binding|
        { id: binding.id, name: binding.name.presence || binding.workflow&.name, event_type: binding.event_type,
          project_id: binding.project_id, project_name: binding.project.name, runs_as: binding.created_by&.name }
      end
    end

    def people_without_agent
      starters = @company.company_memberships.active.direct.where.not(role: "viewer")
      with_agent = AgentCredential.usable_in(@company.id).where(user_id: starters.select(:user_id)).distinct.pluck(:user_id)
      starters.where.not(user_id: with_agent).includes(:user).map { |row| { id: row.user_id, name: row.user.name } }
               .sort_by { |person| person[:name].to_s.downcase }
    end

    private

    def agency_rows
      rows = @company.company_memberships.active.delegated
      @agency_ids ? rows.where(agency_id: @agency_ids) : rows
    end
  end
end
