# frozen_string_literal: true

# The projects each member of a company is on, as owner, collaborator or member of
# a team there (an admin can be in a team without being on the project):
# `{ user_id => [ { id:, name:, owner:, teams: [ { name:, paused: } ] } ] }`.
# Only projects `viewer` can open are named, so the list tells nobody about a
# project they cannot see (docs/design/project-visibility.md).
class MemberProjects
  def self.for_company(company, viewer:)
    projects = Project.for_user_in_company(viewer, company).where.not(state: "archived")
                      .order(:name).pluck(:id, :name, :owner_id)
    project_ids = projects.map(&:first)
    collaborators = ProjectCollaborator.where(project_id: project_ids).pluck(:project_id, :user_id)
                                       .group_by(&:first).transform_values { |rows| rows.map(&:last) }
    teams = teams_by_project(project_ids)

    projects.each_with_object({}) do |(id, name, owner_id), result|
      member_teams = teams.fetch(id, {})
      [ owner_id, *collaborators[id], *member_teams.keys ].uniq.each do |user_id|
        (result[user_id] ||= []) << { id: id, name: name, owner: user_id == owner_id,
                                      teams: member_teams.fetch(user_id, []) }
      end
    end
  end

  def self.teams_by_project(project_ids)
    ProjectTeamMember.joins(:project_team).where(project_teams: { project_id: project_ids })
                     .order("project_teams.name")
                     .pluck("project_teams.project_id", :user_id, "project_teams.name", :paused_at)
                     .each_with_object({}) do |(project_id, user_id, name, paused_at), result|
      ((result[project_id] ||= {})[user_id] ||= []) << { name: name, paused: paused_at.present? }
    end
  end

  private_class_method :teams_by_project
end
