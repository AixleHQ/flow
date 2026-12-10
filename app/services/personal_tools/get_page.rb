# frozen_string_literal: true

module PersonalTools
  # One page, with its password, for a member who can change it, as its settings in Flow
  # show it (docs/design/interactive-pages.md §6.3).
  class GetPage < Base
    include PageSupport

    tool do
      display_name "Get Page"
      description "Get a page: its addresses, latest version, chat, setup step, and its password with the link " \
                  "that carries it, to hand to the page's visitors."
      audience :user
      tags :reviews
      read_only
      returns page: "ToolOutputs::PageResource"
      param :project_id, type: :integer, required: true, description: "The project (see list_projects)."
      param :page_id, type: :integer, required: true, description: PAGE_ID_PARAM
    end

    def execute
      project = find_project!
      authorize!(project, :password?, policy: POLICY, project: project)
      success(page: ToolOutputs::PageResource.new(find_page!(project)).to_h)
    end
  end
end
