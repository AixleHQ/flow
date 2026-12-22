# frozen_string_literal: true

module Pages
  # Comments a person left on the canvas and sent together with a chat message
  # (docs/design/interactive-pages.md §6.5). They become part of the message's body: the
  # list people read in the chat is the list the page agent reads.
  module Comments
    MAX = 50
    LABELS = { "like" => "👍 Keep this", "change" => "✏️ Change this", "question" => "❓ Explain",
               "remove" => "🗑 Remove" }.freeze

    module_function

    def notes(param)
      Array(param).map { |note| PageNote.normalize(note) }
    end

    def refusal(notes)
      return "Send at most #{MAX} comments at once" if notes.size > MAX

      "A comment was not understood" unless notes.all? { |note| PageNote.valid?(note) }
    end

    def body(text, notes)
      return text if notes.empty?

      [ text.presence, list(notes) ].compact.join("\n\n")
    end

    def list(notes)
      "Comments on the canvas:\n#{notes.map { |note| line(note) }.join("\n")}"
    end

    def line(note)
      anchor = note["anchor"].to_h
      head = "- #{LABELS.fetch(note['label'])}"
      head += " on #{quoted(anchor['quote'].squish.truncate(200))}" if anchor["quote"].present?
      place = anchor["file"].present? ? Pages::Feedback.document_target(anchor) : page_place(anchor)
      head += " (#{place})" if place
      text = note["text"].to_s.strip
      text.present? ? "#{head}: #{text.gsub("\n", "\n  ")}" : head
    end

    # A quote picked from the page often carries its own quotation marks (a testimonial).
    def page_place(anchor)
      anchor["flow_id"].presence || anchor["node"].presence || anchor["selector"].presence
    end

    def quoted(quote)
      quote.match?(/\A["'“‘«„]/) ? quote : "“#{quote}”"
    end
  end
end
