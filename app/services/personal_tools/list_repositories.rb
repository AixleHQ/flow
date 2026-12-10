# frozen_string_literal: true

module PersonalTools
  class ListRepositories < Base
    tool do
      display_name "List Repositories"
      description "List the git repositories attached to a project."
      audience :user
      tags :resources
      read_only
      returns project_id: :integer, repositories: [ "ToolOutputs::RepositoryRowResource" ]
      param :project_id, type: :integer, description: "Project id.", required: true
    end

    def execute
      project = find_project!
      authorize!(project, :index?, policy: Web::Company::Projects::RepositoriesPolicy, project: project)
      repositories = project.repositories.limit(100)
      success(project_id: project.id, repositories: ToolOutputs::RepositoryRowResource.new(repositories).to_h)
    end
  end
end
