# frozen_string_literal: true

module ToolOutputs
  # One row of list_project_members. Takes the project's owner_id in params.
  class ProjectMemberResource < BaseResource
    typelize_from User

    attributes :id, :name, :email

    typelize "'owner' | 'collaborator'"
    attribute(:role) { |user| user.id == params[:owner_id] ? "owner" : "collaborator" }
  end
end
