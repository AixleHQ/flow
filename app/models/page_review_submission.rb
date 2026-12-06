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
  validate :notes_shape

  def counts_as_verdict?
    verified? && verdict.in?(%w[looks_good needs_changes])
  end

  LABELS = %w[change remove question like].freeze
  ANCHOR_KEYS = %w[selector flow_id quote prefix suffix node].freeze
  # A `like` or `remove` says enough on its own; a change or a question needs words.
  TEXTLESS_LABELS = %w[like remove].freeze

  private

  def notes_shape
    list = notes
    return errors.add(:notes, "must be a list") unless list.is_a?(Array)
    return errors.add(:notes, "too many (at most #{PageReview::MAX_NOTES})") if list.size > PageReview::MAX_NOTES

    errors.add(:notes, "each note needs a label and an anchor, and text unless it is a like or remove") unless list.all? { |n| valid_note?(n) }
    errors.add(:base, "review too long") if notes.to_json.bytesize + note.to_s.bytesize > PageReview::MAX_BYTES
  end

  def valid_note?(note)
    return false unless note.is_a?(Hash) && LABELS.include?(note["label"].to_s)

    # A note from the canvas toolkit (send, choose, set) points at no place.
    anchor = note["anchor"]
    return false unless anchor.nil? || (anchor.is_a?(Hash) && (anchor.keys - ANCHOR_KEYS).empty?)
    return false unless anchor.to_h.values.all? { |value| value.is_a?(String) && value.size <= 1_000 }

    note["text"].to_s.strip.present? || TEXTLESS_LABELS.include?(note["label"].to_s)
  end
end
