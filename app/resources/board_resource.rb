# frozen_string_literal: true

class BoardResource < ApplicationResource
  attributes :id, :key, :name, :preset_origin, :created_at, :updated_at

  typelize :number
  attribute :version do |board|
    board.lock_version
  end

  # The board's columns that sit on no other board: deleting the board leaves
  # them on none, and the delete confirm names them.
  typelize "string[]"
  attribute :orphaned_column_names, if: proc { params[:include_orphans] } do |board|
    Boards::Destroy.orphaned_columns(board).map(&:name)
  end

  typelize "BoardColumn[]"
  attribute :board_columns, if: proc { params[:include_columns] } do |board|
    # params carries `snake_keys` through to the nested columns.
    board.ordered_columns.with_tasks_count.preload(:boards, column_workflow_binding: :workflow)
         .map { |c| BoardColumnResource.new(c, params: params).to_h }
  end
end
