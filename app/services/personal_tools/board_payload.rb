# frozen_string_literal: true

module PersonalTools
  module BoardPayload
    module_function

    def for(board)
      { key: board.key, name: board.name, version: board.lock_version,
        columns: board.ordered_columns.map { |c| { id: c.id, name: c.name, position: c.board_position } } }
    end
  end
end
