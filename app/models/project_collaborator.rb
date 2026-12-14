# frozen_string_literal: true

class ProjectCollaborator < ApplicationRecord
  # Associations
  belongs_to :project
  belongs_to :user

  # Validations
  validates :user_id, uniqueness: { scope: :project_id, message: "is already a collaborator on this project" }
  validate :user_belongs_to_same_company
  validate :user_is_not_owner
  validate :project_is_not_private

  after_destroy_commit :leave_project_teams

  private

  def leave_project_teams
    ProjectTeams::Management.prune!(user, company_id: project.company_id,
                                          reason: "no longer a member of project \"#{project.name}\"")
  end

  def user_belongs_to_same_company
    return unless user && project
    # An invitee can be put on the project ahead of accepting: Project#accessible_by?
    # and Project.for_user still want an active membership, so they reach it then.
    return if user.company_memberships.active_or_invited.exists?(company_id: project.company_id)

    errors.add(:user, "must belong to the same company as the project")
  end

  def project_is_not_private
    return unless project&.visibility_private?

    errors.add(:base, "A private project has no members besides its owner")
  end

  def user_is_not_owner
    return unless user && project
    return if project.owner_id != user.id

    errors.add(:user, "cannot be a collaborator on their own project")
  end
end
