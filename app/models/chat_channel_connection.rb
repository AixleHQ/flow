# frozen_string_literal: true

# A chat channel connected to a company. Only redeeming a connect code inside
# the channel creates one (Chat::ChannelConnect), so the channel's own members
# decided it (docs/design/shared-chat-workspaces.md §8).
#
# A connection binds to one project (`project_id`) or to the whole company
# (`project_id` null). A company-wide channel serves every project; a
# project-scoped channel serves only its project (§6.4, decisions 15 & 25
# superseded 2026-12-03). A company cannot hold both a company-wide and a
# project-scoped connection to the same channel: the two would double-serve the
# project, so one is refused.
class ChatChannelConnection < ApplicationRecord
  belongs_to :chat_conversation
  belongs_to :company
  belongs_to :project, optional: true
  belongs_to :requested_by, class_name: "User", optional: true

  validates :chat_conversation_id, uniqueness: { scope: %i[company_id project_id] }
  validate :conversation_connectable
  validate :project_in_company
  validate :scope_not_mixed

  scope :for_company, ->(company) { where(company_id: company.is_a?(Company) ? company.id : company) }
  scope :company_wide, -> { where(project_id: nil) }
  # The connections that serve `project`: its own, and the company-wide ones.
  scope :serving_project, ->(project) {
    where(company_id: project.company_id).where("project_id IS NULL OR project_id = ?", project.id)
  }

  private

  def conversation_connectable
    errors.add(:chat_conversation, "is a direct chat") if chat_conversation&.direct?
  end

  def project_in_company
    return if project.nil? || project.company_id == company_id

    errors.add(:project, "must belong to the same company")
  end

  # Company-wide and project-scoped connections to the same channel in one
  # company exclude each other (a company-wide one already serves the project).
  def scope_not_mixed
    siblings = ChatChannelConnection.where(chat_conversation_id: chat_conversation_id, company_id: company_id)
    siblings = siblings.where.not(id: id) if persisted?

    if project_id.nil? && siblings.where.not(project_id: nil).exists?
      errors.add(:base, "This channel is already connected to this company for a project — it can't also be company-wide")
    elsif project_id.present? && siblings.company_wide.exists?
      errors.add(:base, "This channel is already connected to this company for the whole company — it can't also be project-scoped")
    end
  end
end
