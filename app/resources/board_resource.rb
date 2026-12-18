# frozen_string_literal: true

class BoardResource < ApplicationResource
  attributes :id, :key, :name, :preset_origin, :created_at, :updated_at

  typelize :number
  attribute :version do |board|
    board.lock_version
  end

  typelize "BoardColumn[]"
  attribute :board_columns, if: proc { params[:include_columns] } do |board|
    # params carries `snake_keys` through to the nested columns.
    board.ordered_columns.with_tasks_count.preload(:boards, column_workflow_binding: :workflow)
         .map { |c| BoardColumnResource.new(c, params: params).to_h }
  end
end
