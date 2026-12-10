# frozen_string_literal: true

module ToolOutputs
  # update_workflow: the workflow's name, description and base resources after the change, and
  # the fields the call changed (params[:updated_fields]).
  class UpdatedWorkflowResource < BaseResource
    typelize_from Workflow
    typelize(**WorkflowResource::BASE_LISTS.index_with { "number[]" }, inherit_all_project_resources: :boolean)

    attributes :id, :name, :description, *WorkflowResource::BASE_LISTS, :inherit_all_project_resources

    typelize "string[]"
    attribute(:updated_fields) { params[:updated_fields] }
  end
end
