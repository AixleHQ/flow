# frozen_string_literal: true

class TaskComment < ApplicationRecord
  extend Enumerize

  belongs_to :board_task, touch: true
  belongs_to :author, class_name: "User", optional: true
  # Threads are one level deep: a reply's parent is the comment that starts the thread.
  belongs_to :parent, class_name: "TaskComment", optional: true, inverse_of: :replies
  has_many :replies, -> { order(:created_at, :id) }, class_name: "TaskComment", foreign_key: :parent_id,
                                                     inverse_of: :parent, dependent: :destroy
  has_many :mentions, -> { order(:id) }, class_name: "TaskCommentMention", inverse_of: :task_comment,
                                         dependent: :destroy

  enumerize :author_type, in: %i[human agent system], default: :human

  validates :body, presence: true
  validate :parent_on_same_task

  before_validation { self.parent = parent.parent if parent&.parent_id }

  EDIT_WINDOW = 3.hours

  def editable_by?(user)
    author_id == user&.id && author_type.human? && created_at > EDIT_WINDOW.ago
  end

  def deletable_by?(user) = editable_by?(user)

  scope :with_tag, ->(tag) { where("? = ANY(tags)", tag) }
  scope :with_details, -> { includes(:author, mentions: %i[user project_team resolved_by]) }
  scope :by_author_type, ->(type) { where(author_type: type) }

  class << self
    def timestamp_attributes_for_update
      []
    end

    def ransackable_attributes(_auth_object = nil)
      %w[body author_id author_type created_at]
    end

    def ransackable_associations(_auth_object = nil)
      %w[board_task author]
    end

    def ransackable_scopes(_auth_object = nil)
      %w[with_tag by_author_type]
    end
  end

  private

  def parent_on_same_task
    return unless parent_id

    errors.add(:parent, "must be a comment on the same task") unless parent&.board_task_id == board_task_id
  end
end
