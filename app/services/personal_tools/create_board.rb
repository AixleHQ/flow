# frozen_string_literal: true

module PersonalTools
  class CreateBoard < Base
    tool do
      display_name "Create Board"
      description "Add a board to a project that has one (setup_board makes the first). A board is an " \
                  "ordered selection of the project's columns: pass existing column ids in `column_ids` (from " \
                  "list_board_columns) and/or `new_columns` to create columns placed after them. A column can " \
                  "sit on several boards; column names are unique in the project. The key (2–5 letters or " \
                  "digits) is derived from the name when left out."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id (from list_projects).", required: true
      param :name, type: :string, description: "Board name, unique in the project.", required: true
      param :key, type: :string, description: "Board key, 2–5 letters or digits; MAP is reserved."
      param :column_ids, type: :array, items: { type: "integer" },
                         description: "Project column ids, in board order."
      param :new_columns, type: :array, description: "Columns to create, placed after column_ids.",
                          items: { type: "object", properties: { name: { type: "string" }, purpose: { type: "string" } },
                                   required: [ "name" ] }
    end

    def execute
      project = find_project!
      authorize!(project, :create?, policy: Web::Company::Projects::BoardsPolicy, project: project)
      board = Boards::Compose.new(project, actor: user, actor_type: :human, source: "mcp")
                             .create!(name: params[:name], key: params[:key],
                                      column_ids: params[:column_ids], new_columns: params[:new_columns])
      success(BoardPayload.for(board))
    rescue Boards::Error, ActiveRecord::RecordNotFound => e
      error(e.message)
    end
  end
end
