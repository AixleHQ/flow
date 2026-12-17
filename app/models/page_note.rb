# frozen_string_literal: true

# A note on a page's canvas: a reaction label, its text and where on the page it points.
# A review submission holds them, and a chat message can carry them as comments.
module PageNote
  LABELS = %w[change remove question like].freeze
  # `file` names the page's document the note is on (documents/report.docx), shown in
  # Flow's document viewer; without it the note is on the page itself.
  ANCHOR_KEYS = %w[selector flow_id quote prefix suffix node file].freeze
  # A `like` or `remove` says enough on its own; a change or a question needs words.
  TEXTLESS_LABELS = %w[like remove].freeze

  module_function

  def normalize(note)
    raw = note.respond_to?(:to_unsafe_h) ? note.to_unsafe_h : note
    raw = {} unless raw.is_a?(Hash)
    raw = raw.deep_transform_keys { |key| key.to_s.underscore }
    anchor = raw["anchor"].respond_to?(:to_h) ? raw["anchor"].to_h.compact.transform_values(&:to_s) : nil
    { "label" => raw["label"].to_s, "text" => raw["text"].to_s, "anchor" => anchor.presence }.compact
  end

  def valid?(note)
    return false unless note.is_a?(Hash) && LABELS.include?(note["label"].to_s)

    # A note from the canvas toolkit (send, choose, set) points at no place.
    anchor = note["anchor"]
    return false unless anchor.nil? || (anchor.is_a?(Hash) && (anchor.keys - ANCHOR_KEYS).empty?)
    return false unless anchor.to_h.values.all? { |value| value.is_a?(String) && value.size <= 1_000 }

    note["text"].to_s.strip.present? || TEXTLESS_LABELS.include?(note["label"].to_s)
  end
end
