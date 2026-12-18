# frozen_string_literal: true

require "test_helper"

module Pages
  class CommentsTest < ActiveSupport::TestCase
    test "a comment on the page names its place, one on a document names the file and its page" do
      notes = Comments.notes([
                               { label: "change", text: "Bigger", anchor: { flowId: "hero", quote: "Plan" } },
                               { label: "question", text: "Why?",
                                 anchor: { file: "documents/report.docx", flowId: "page-3", selector: "p", quote: "12" } }
                             ])

      assert_equal <<~TEXT.chomp, Comments.body("Two things", notes)
        Two things

        Comments on the canvas:
        - ✏️ Change this on “Plan” (hero): Bigger
        - ❓ Explain on “12” (file documents/report.docx, page 3): Why?
      TEXT
    end
  end
end
