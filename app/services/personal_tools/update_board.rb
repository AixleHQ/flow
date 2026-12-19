# frozen_string_literal: true

module PersonalTools
  class UpdateBoard < Base
    tool do
      display_name "Update Board"
      description "Rename a board, change its key, or replace its columns. `column_ids` REPLACES the board's " \
                  "columns, in order: read them first with list_boards and send the whole list. Columns left " \
                  "out stay in the project with their tasks. `new_columns` creates columns placed after " \
                  "column_ids. Pass the `version` list_boards returned: a board changed since then is refused."
      audience :user
      tags :board
      param :project_id, type: :integer, description: "Project id (from list_projects).", required: true
      param :board, type: :string, description: "Board key (from list_boards).", required: true
      param :version, type: :integer, description: "The board's version, from list_boards.", required: true
      param :name, type: :string, description: "New board name."
      param :key, type: :string, description: "New board key, 2–5 letters or digits; MAP is reserved."
      param :column_ids, type: :array, items: { type: "integer" },
                         description: "Project column ids, in board order. Replaces the board's columns."
      param :new_columns, type: :array, description: "Columns to create, placed after column_ids.",
                          items: { type: "object", properties: { name: { type: "string" }, purpose: { type: "string" } },
                                   required: [ "name" ] }
    end

    def execute
      project = find_project!
      authorize!(project, :update?, policy: Web::Company::Projects::BoardsPolicy, project: project)
      board = board_resolver(project).require!(params[:board])
      board = Boards::Compose.new(project, actor: user, actor_type: :human, source: "mcp")
                             .update!(board, version: params[:version], name: params[:name], key: params[:key],
                                             column_ids: params[:column_ids], new_columns: params[:new_columns])
      success(BoardPayload.for(board))
    rescue Boards::Error, ActiveRecord::RecordNotFound => e
      error(e.message)
    end
  end
end
