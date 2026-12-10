# frozen_string_literal: true

# One reviewer's feedback on an open review: notes on places of the page, a
# verdict and a general note. A visitor's name is unverified, a member's is theirs.
class PageReviewSubmission < ApplicationRecord
  extend Enumerize

  belongs_to :page_review, inverse_of: :submissions
  belongs_to :user, optional: true

  enumerize :verdict, in: %i[looks_good needs_changes none], default: :none
  enumerize :via, in: %i[page flow mcp]

  validates :reviewer_name, presence: true, length: { maximum: 80 }
  validates :note, length: { maximum: 8_000 }
  validates :page_version, numericality: { only_integer: true, greater_than: 0 }, allow_nil: true
  validate :notes_shape

  def counts_as_verdict?
    verified? && verdict.in?(%w[looks_good needs_changes])
  end

  # Nil on a gated review: its feedback goes to the task's next run, not to a session.
  def delivery_state
    return nil unless page_review.interactive?
    return "delivered" if delivered_at

    page_review.session_reachable? ? "waiting" : "undeliverable"
  end

  private

  def notes_shape
    list = notes
    return errors.add(:notes, "must be a list") unless list.is_a?(Array)
    return errors.add(:notes, "too many (at most #{PageReview::MAX_NOTES})") if list.size > PageReview::MAX_NOTES

    errors.add(:notes, "each note needs a label and an anchor, and text unless it is a like or remove") unless list.all? { |n| PageNote.valid?(n) }
    errors.add(:base, "review too long") if notes.to_json.bytesize + note.to_s.bytesize > PageReview::MAX_BYTES
  end
end
