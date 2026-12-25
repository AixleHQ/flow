# frozen_string_literal: true

# The projects each member of a company is on, as owner or collaborator, with
# the teams they are in there: `{ user_id => [ { id:, name:, owner:, teams: } ] }`.
# Only projects `viewer` can open are named, so the list tells nobody about a
# project they cannot see (docs/design/project-visibility.md).
class MemberProjects
  def self.for_company(company, viewer:)
    projects = Project.for_user_in_company(viewer, company).where.not(state: "archived")
                      .order(:name).pluck(:id, :name, :owner_id)
    project_ids = projects.map(&:first)
    collaborators = ProjectCollaborator.where(project_id: project_ids).pluck(:project_id, :user_id)
                                       .group_by(&:first).transform_values { |rows| rows.map(&:last) }
    teams = team_names(project_ids)

    projects.each_with_object({}) do |(id, name, owner_id), result|
      [ owner_id, *collaborators[id] ].uniq.each do |user_id|
        (result[user_id] ||= []) << { id: id, name: name, owner: user_id == owner_id,
                                      teams: teams.fetch([ id, user_id ], []) }
      end
    end
  end

  def self.team_names(project_ids)
    ProjectTeamMember.joins(:project_team).where(project_teams: { project_id: project_ids })
                     .order("project_teams.name")
                     .pluck("project_teams.project_id", :user_id, "project_teams.name")
                     .group_by { |project_id, user_id, _| [ project_id, user_id ] }
                     .transform_values { |rows| rows.map(&:last) }
  end

  private_class_method :team_names
end
