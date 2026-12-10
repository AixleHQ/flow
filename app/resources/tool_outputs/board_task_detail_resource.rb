# frozen_string_literal: true

module ToolOutputs
  # get_board_task: BoardTaskResource's fields, then the files attached to the task. Render it with
  # `snake_keys: true`: without it ApplicationResource camelizes the keys inside gates and runs.
  #
  # A subclass rather than `all_of("BoardTaskResource", …)`: an outputSchema's root has to be an object.
  class BoardTaskDetailResource < ::BoardTaskResource
    typelize_from BoardTask
    transform_keys :none

    many :task_assets, proc { |assets| assets.order(created_at: :desc) }, key: :assets, resource: TaskAssetRowResource
  end
end
