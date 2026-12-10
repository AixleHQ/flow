# frozen_string_literal: true

module ToolOutputs
  class ProjectRowResource < BaseResource
    typelize_from Project

    attributes :id, :company_id, :name, :slug, :description, :state
  end
end
