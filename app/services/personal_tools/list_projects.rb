# frozen_string_literal: true

module PersonalTools
  class ListProjects < Base
    tool do
      display_name "List Projects"
      description "List the projects you can access in every company you belong to, each with its " \
                  "`company_id` and the ids to use in other tools."
      audience :user
      tags :account
      read_only
      returns projects: [ "ToolOutputs::ProjectRowResource" ]
      input_schema(type: "object", properties: {}, required: [])
    end

    def execute
      success(projects: ToolOutputs::ProjectRowResource.new(accessible_projects.to_a).to_h)
    end
  end
end
