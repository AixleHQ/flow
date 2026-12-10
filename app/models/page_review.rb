# frozen_string_literal: true

# A page open for feedback (docs/design/interactive-pages.md §6.9). An interactive
# session gets the feedback as it comes and its person closes the review; an
# automatic step leaves its board task waiting on a review gate, which a member's
# verdict resolves.
class PageReview < ApplicationRecord
  extend Enumerize

  MAX_NOTES = 200
  MAX_BYTES = 64.kilobytes

  belongs_to :page, inverse_of: :reviews
  belongs_to :project
  belongs_to :session, class_name: "TerminalSession", optional: true
  belongs_to :step_run, optional: true
  belongs_to :workflow_run, optional: true
  belongs_to :board_task, optional: true
  belongs_to :gate, optional: true
  belongs_to :requested_by, class_name: "User", optional: true
  belongs_to :closed_by, class_name: "User", optional: true

  has_many :submissions, -> { order(:created_at) }, class_name: "PageReviewSubmission", inverse_of: :page_review,
                                                    dependent: :delete_all

  # interactive: opened by an interactive session, closed by its person.
  # gated: opened by an automatic step; a member's verdict closes it.
  enumerize :mode, in: %i[interactive gated], predicates: true
  enumerize :state, in: %i[open completed], default: :open, predicates: true, scope: :shallow
  enumerize :verdict, in: %i[approved changes_requested]
  enumerize :closed_reason, in: %i[session_ended]

  validates :note, length: { maximum: 4_000 }
  validates :page_version, presence: true

  def reviewed_by?(user)
    submissions.exists?(user_id: user.id)
  end

  # A visitor who closed the review from the page's chat has only the name they gave.
  def closer_name
    closed_by&.name || ("#{closed_by_name} (unverified)" if closed_by_name.present?)
  end

  # Whether feedback can still reach the interactive session that asked. Memoized: every
  # submission shown with the review asks.
  def session_reachable?
    return @session_reachable if defined?(@session_reachable)

    @session_reachable = interactive? && Pages::Delivery.reachable(session).present?
  end

  def feedback_dir
    "/workspace/pages/#{page.public_id}/reviews"
  end
end
