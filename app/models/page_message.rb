# frozen_string_literal: true

# One entry of a page's chat transcript: a visitor's or a member's message, or the
# page agent's reply. Visitor text reaches the agent only as a file (§6.5).
class PageMessage < ApplicationRecord
  extend Enumerize

  MAX_BYTES = 8.kilobytes
  REPLY_MAX_BYTES = 32.kilobytes
  QUEUE_LIMIT = 50

  belongs_to :page, inverse_of: :messages
  belongs_to :user, optional: true

  enumerize :role, in: %i[visitor member agent], predicates: true
  enumerize :via, in: %i[page canvas flow]
  enumerize :state, in: %i[queued delivered answered], predicates: true

  validates :n, presence: true
  validates :body, presence: true
  validate :body_size

  scope :queued, -> { where(state: "queued") }
  scope :current_conversation, ->(page) { where(conversation: page.conversation_number) }

  # What the person typed, without the comments `Pages::Comments.body` put into the body.
  def text
    return body if notes.blank?

    body.delete_suffix(Pages::Comments.list(notes)).strip
  end

  # The message a thread hangs on: threads are one level deep.
  def thread_n
    reply_to_n || n
  end

  def verified?
    user_id.present?
  end

  private

  def body_size
    limit = agent? ? REPLY_MAX_BYTES : MAX_BYTES
    errors.add(:body, "is too long (at most #{limit / 1024} KB)") if body.to_s.bytesize > limit
  end
end
