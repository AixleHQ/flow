# frozen_string_literal: true

require "test_helper"

class PageReviewSubmissionTest < ActiveSupport::TestCase
  setup do
    @review = create(:page_review, page: create(:page, :published))
  end

  def submission(notes, **attrs)
    build(:page_review_submission, page_review: @review, notes: notes, **attrs)
  end

  test "notes with a label, an anchor and text, or a like or remove on its own, are valid" do
    record = submission([
      { "label" => "change", "text" => "Bigger heading", "anchor" => { "selector" => "h1", "quote" => "Plan" } },
      { "label" => "question", "text" => "Why this order?", "anchor" => { "flow_id" => "step-2" } },
      { "label" => "like", "anchor" => { "node" => "A" } },
      { "label" => "remove", "anchor" => { "selector" => ".footer" } },
      { "label" => "change", "text" => "Sent from a canvas control" }
    ])

    assert record.valid?, record.errors.full_messages.to_sentence
  end

  test "a change or a question without words, an unknown label or an unknown anchor key is refused" do
    [
      { "label" => "change", "anchor" => { "selector" => "h1" } },
      { "label" => "question", "text" => "  " },
      { "label" => "praise", "text" => "Nice" },
      { "label" => "change", "text" => "x", "anchor" => { "href" => "https://example.com" } },
      { "label" => "change", "text" => "x", "anchor" => { "selector" => { "nested" => true } } },
      { "label" => "change", "text" => "x", "anchor" => { "quote" => "q" * 1_001 } },
      { "label" => "change", "text" => "x", "anchor" => "h1" },
      "just a string"
    ].each do |note|
      record = submission([ note ])
      assert_not record.valid?, note.inspect
      assert record.errors.key?(:notes), note.inspect
    end
  end

  test "notes must be a list of at most 200" do
    assert_not submission({ "label" => "like" }).valid?
    assert submission(Array.new(PageReview::MAX_NOTES) { { "label" => "like" } }).valid?

    too_many = submission(Array.new(PageReview::MAX_NOTES + 1) { { "label" => "like" } })
    assert_not too_many.valid?
    assert_includes too_many.errors[:notes], "too many (at most 200)"
  end

  test "a review larger than 64 KB in all is refused" do
    notes = Array.new(70) { { "label" => "change", "text" => "t" * 1_000 } }

    record = submission(notes)

    assert_not record.valid?
    assert_includes record.errors[:base], "review too long"
  end

  test "only a verified reviewer's looks good or needs changes counts as a verdict" do
    member = @review.project.owner

    assert submission([], user: member, verified: true, verdict: "looks_good").counts_as_verdict?
    assert submission([], user: member, verified: true, verdict: "needs_changes").counts_as_verdict?
    assert_not submission([], user: member, verified: true, verdict: "none").counts_as_verdict?
    assert_not submission([], verified: false, verdict: "looks_good").counts_as_verdict?
  end

  test "a reviewer needs a name of at most 80 characters" do
    assert_not submission([], reviewer_name: "").valid?
    assert_not submission([], reviewer_name: "n" * 81).valid?
  end
end
