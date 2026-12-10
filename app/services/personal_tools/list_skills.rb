# frozen_string_literal: true

module PersonalTools
  class ListSkills < Base
    tool do
      display_name "List Skills"
      description "List the skills available in a project."
      audience :user
      tags :resources
      read_only
      returns project_id: :integer, skills: [ "ToolOutputs::SkillRowResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::SkillsPolicy, project: project)

      skills = Skill.visible_for_project(project).limit(100)
      success(project_id: project.id, skills: ToolOutputs::SkillRowResource.new(skills).to_h)
    end
  end
end
