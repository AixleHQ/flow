# frozen_string_literal: true

module ToolOutputs
  # A file a workflow run produced.
  class RunOutputResource < BaseResource
    typelize_from WorkflowRunAsset

    attributes :id, :name

    typelize "number | null"
    attribute(:size, &:file_size)

    attributes :content_type

    typelize "number | null"
    attribute(:step_run_id, &:produced_by_step_run_id)
  end
end
